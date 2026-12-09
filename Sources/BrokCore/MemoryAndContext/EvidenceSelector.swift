import Foundation

public protocol EvidenceQueryExpander: Sendable {
  func expandQuery(_ prompt: String) async throws -> [String]
}

public struct EvidencePacket: Equatable, Sendable {
  public var memoryEntries: [MemoryEntry]
  public var historyMessages: [StoredMessage]
  public var usedFallbackFTSOnly: Bool

  public init(
    memoryEntries: [MemoryEntry],
    historyMessages: [StoredMessage],
    usedFallbackFTSOnly: Bool
  ) {
    self.memoryEntries = memoryEntries
    self.historyMessages = historyMessages
    self.usedFallbackFTSOnly = usedFallbackFTSOnly
  }

  public var isEmpty: Bool {
    memoryEntries.isEmpty && historyMessages.isEmpty
  }
}

/// Pre-turn evidence retrieval under a strict 1,000 ms (configurable) deadline.
/// Races optional helper-model query expansion against the deadline and falls back
/// deterministically to SQLite FTS5 lexical recall, tracking per-session delivered IDs
/// so resumed turns never re-send unchanged packets.
public actor EvidenceSelector {
  private struct DeliveredMemoryStamp: Equatable {
    var entryID: String
    var updatedAtMs: Int64
  }

  private var deliveredMemoriesBySession: [String: [String: Int64]] = [:]
  private var deliveredMessagesBySession: [String: Set<String>] = [:]
  private let expander: (any EvidenceQueryExpander)?
  private let deadlineMs: Int

  public init(expander: (any EvidenceQueryExpander)? = nil, deadlineMs: Int = 1_000) {
    self.expander = expander
    self.deadlineMs = max(10, deadlineMs)
  }

  public func selectEvidence(
    for prompt: String,
    sessionID: String,
    scopes: [MemoryScopeFilter] = [.person],
    connectedApps: Set<String> = [],
    memoryStore: MemoryStore,
    turnStore: TurnFenceStore,
    memoryLimit: Int = 8,
    historyLimit: Int = 6
  ) async throws -> EvidencePacket {
    let (searchTerms, timedOut) = await resolveTerms(prompt: prompt)
    let combinedQuery = searchTerms.joined(separator: " ")

    let candidateMemories = try await memoryStore.find(
      query: combinedQuery,
      scopes: scopes,
      connectedApps: connectedApps,
      limit: memoryLimit * 2
    )

    let candidateMessages = try await turnStore.searchMessages(
      query: combinedQuery,
      limit: historyLimit * 2
    )

    var seenMem = deliveredMemoriesBySession[sessionID] ?? [:]
    var freshMemories: [MemoryEntry] = []
    for entry in candidateMemories {
      if seenMem[entry.id] != entry.updatedAtMs {
        freshMemories.append(entry)
        seenMem[entry.id] = entry.updatedAtMs
        if freshMemories.count >= memoryLimit { break }
      }
    }
    deliveredMemoriesBySession[sessionID] = seenMem

    var seenMsg = deliveredMessagesBySession[sessionID] ?? []
    var freshMessages: [StoredMessage] = []
    for msg in candidateMessages where !seenMsg.contains(msg.id) {
      freshMessages.append(msg)
      seenMsg.insert(msg.id)
      if freshMessages.count >= historyLimit { break }
    }
    deliveredMessagesBySession[sessionID] = seenMsg

    return EvidencePacket(
      memoryEntries: freshMemories,
      historyMessages: freshMessages,
      usedFallbackFTSOnly: timedOut || expander == nil
    )
  }

  public func resetSession(_ sessionID: String) {
    deliveredMemoriesBySession.removeValue(forKey: sessionID)
    deliveredMessagesBySession.removeValue(forKey: sessionID)
  }

  private func resolveTerms(prompt: String) async -> (terms: [String], timedOut: Bool) {
    guard let expander else {
      return ([prompt], true)
    }

    let budgetNs = UInt64(deadlineMs) * 1_000_000
    enum RaceResult: Sendable {
      case expanded([String])
      case timedOut
    }

    return await withTaskGroup(of: RaceResult.self) { group in
      group.addTask {
        do {
          let terms = try await expander.expandQuery(prompt)
          return .expanded(terms.isEmpty ? [prompt] : terms)
        } catch {
          return .timedOut
        }
      }
      group.addTask {
        try? await Task.sleep(nanoseconds: budgetNs)
        return .timedOut
      }

      let first = await group.next() ?? .timedOut
      group.cancelAll()
      switch first {
      case .expanded(let terms):
        return (terms, false)
      case .timedOut:
        return ([prompt], true)
      }
    }
  }
}
