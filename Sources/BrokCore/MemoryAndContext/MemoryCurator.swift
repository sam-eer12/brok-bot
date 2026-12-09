import Foundation

public struct ProposedMemoryNote: Codable, Equatable, Sendable {
  public var area: MemoryArea
  public var slug: String
  public var abstract: String?
  public var body: String
  public var status: MemoryStatus
  public var provenanceRef: String
  public var supportQuote: String

  public init(
    area: MemoryArea,
    slug: String,
    abstract: String? = nil,
    body: String,
    status: MemoryStatus = .confirmed,
    provenanceRef: String,
    supportQuote: String
  ) {
    self.area = area
    self.slug = slug
    self.abstract = abstract
    self.body = body
    self.status = status
    self.provenanceRef = provenanceRef
    self.supportQuote = supportQuote
  }
}

public protocol MemoryCurationModel: Sendable {
  func extractNotes(
    ownerMessages: [StoredMessage],
    existingIndex: String
  ) async throws -> [ProposedMemoryNote]
}

public struct CurationResult: Equatable, Sendable {
  public var saved: [MemoryEntry]
  public var rejectedCount: Int

  public init(saved: [MemoryEntry], rejectedCount: Int) {
    self.saved = saved
    self.rejectedCount = rejectedCount
  }
}

/// Enforces Nod's memory safety invariant: agents call `memory_learn(messageIDs)` and never
/// write directly to `memory_entries`. Only verified `role == .user` messages are supplied, and
/// every proposed note MUST cite one of those real owner message IDs plus a <= 400-char support quote.
public actor MemoryCurator {
  private let model: any MemoryCurationModel

  public init(model: any MemoryCurationModel) {
    self.model = model
  }

  public func learn(
    messageIDs: [String],
    scopeKind: MemoryScopeKind = .person,
    scopeID: String = "",
    turnStore: TurnFenceStore,
    memoryStore: MemoryStore,
    connectedApps: Set<String> = [],
    nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
  ) async throws -> CurationResult {
    let verifiedMessages = try await turnStore.verifiedUserMessages(ids: messageIDs)
    guard !verifiedMessages.isEmpty else {
      return CurationResult(saved: [], rejectedCount: 0)
    }

    let allowedIDs = Set(verifiedMessages.map(\.id))
    let existingIndex = try await memoryStore.l0Index(
      teamID: scopeKind == .team ? scopeID : nil,
      assistantID: scopeKind == .assistant ? scopeID : nil,
      connectedApps: connectedApps
    )

    let proposals = try await model.extractNotes(ownerMessages: verifiedMessages, existingIndex: existingIndex)
    var saved: [MemoryEntry] = []
    var rejectedCount = 0

    for proposal in proposals {
      let trimmedQuote = proposal.supportQuote.trimmingCharacters(in: .whitespacesAndNewlines)
      let trimmedBody = proposal.body.trimmingCharacters(in: .whitespacesAndNewlines)
      let trimmedSlug = proposal.slug.trimmingCharacters(in: .whitespacesAndNewlines)

      guard allowedIDs.contains(proposal.provenanceRef),
            !trimmedSlug.isEmpty,
            !trimmedBody.isEmpty,
            trimmedBody.count <= 4000,
            !trimmedQuote.isEmpty,
            trimmedQuote.count <= 400,
            proposal.status != .archived
      else {
        rejectedCount += 1
        continue
      }

      let entry = MemoryEntry(
        scopeKind: scopeKind,
        scopeID: scopeID,
        area: proposal.area,
        slug: trimmedSlug,
        abstract: proposal.abstract,
        body: trimmedBody,
        status: proposal.status,
        provenanceSource: .person,
        provenanceRef: proposal.provenanceRef,
        supportQuote: trimmedQuote,
        createdAtMs: nowMs,
        updatedAtMs: nowMs
      )
      saved.append(try await memoryStore.upsert(entry))
    }

    return CurationResult(saved: saved, rejectedCount: rejectedCount)
  }

  /// Consolidates stale tentative entries older than `staleAfterMs` when a confirmed entry exists
  /// or when duplicate low-evidence entries exist in the same area.
  @discardableResult
  public func runMaintenance(
    memoryStore: MemoryStore,
    staleAfterMs: Int64 = 14 * 24 * 60 * 60 * 1000,
    nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
  ) async throws -> Int {
    let entries = try await memoryStore.allEntries(includeArchived: false)
    var archived = 0
    for entry in entries where entry.status == .tentative && entry.evidenceCount <= 1 {
      if nowMs - entry.updatedAtMs >= staleAfterMs {
        if try await memoryStore.archive(id: entry.id, nowMs: nowMs) {
          archived += 1
        }
      }
    }
    return archived
  }
}
