import Foundation

public enum SwarmMessageKind: String, Codable, Sendable, Equatable {
  case brief
  case statusUpdate
  case mention
  case handoff
  case review
  case completed
}

public struct SwarmMessage: Codable, Equatable, Identifiable, Sendable {
  public var id: String
  public var teamID: String
  public var fromAgentID: String
  public var mentions: [String]
  public var kind: SwarmMessageKind
  public var body: String
  public var worktreePath: String?
  public var createdAtMs: Int64

  public init(
    id: String = UUID().uuidString,
    teamID: String,
    fromAgentID: String,
    mentions: [String]? = nil,
    kind: SwarmMessageKind = .statusUpdate,
    body: String,
    worktreePath: String? = nil,
    createdAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
  ) {
    self.id = id
    self.teamID = teamID
    self.fromAgentID = fromAgentID
    self.mentions = mentions ?? Self.extractMentions(from: body)
    self.kind = kind
    self.body = body
    self.worktreePath = worktreePath
    self.createdAtMs = createdAtMs
  }

  public static func extractMentions(from text: String) -> [String] {
    guard let regex = try? NSRegularExpression(pattern: #"@([A-Za-z0-9_-]{1,48})"#) else {
      return []
    }
    let nsText = text as NSString
    let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
    var seen: Set<String> = []
    var ordered: [String] = []
    for match in matches where match.numberOfRanges > 1 {
      let handle = nsText.substring(with: match.range(at: 1))
      if seen.insert(handle).inserted {
        ordered.append(handle)
      }
    }
    return ordered
  }
}

public enum SwarmBoardEvent: Sendable, Equatable {
  case posted(SwarmMessage)
  case slotAcquired(agentID: String, turnID: String)
  case slotReleased(agentID: String, turnID: String)
}

public enum SwarmConcurrencyError: Error, LocalizedError, Sendable, Equatable {
  case maxConcurrencyReached(limit: Int)

  public var errorDescription: String? {
    switch self {
    case .maxConcurrencyReached(let limit):
      return "Swarm concurrency limit reached (\(limit) active agent turns)."
    }
  }
}

/// Multi-agent Swarm Board message bus and concurrency slot coordinator (default limit: 3).
public actor SwarmBoard {
  public private(set) var maxConcurrency: Int
  private var activeSlots: [String: String] = [:] // turnID -> agentID
  private var messagesByTeam: [String: [SwarmMessage]] = [:]
  private var subscribers: [UUID: AsyncStream<SwarmBoardEvent>.Continuation] = [:]

  public init(maxConcurrency: Int = 3) {
    self.maxConcurrency = max(1, maxConcurrency)
  }

  public func setMaxConcurrency(_ limit: Int) {
    maxConcurrency = max(1, limit)
  }

  public func acquireSlot(turnID: String, agentID: String) throws {
    if activeSlots[turnID] != nil { return }
    guard activeSlots.count < maxConcurrency else {
      throw SwarmConcurrencyError.maxConcurrencyReached(limit: maxConcurrency)
    }
    activeSlots[turnID] = agentID
    broadcast(.slotAcquired(agentID: agentID, turnID: turnID))
  }

  public func releaseSlot(turnID: String) {
    if let agentID = activeSlots.removeValue(forKey: turnID) {
      broadcast(.slotReleased(agentID: agentID, turnID: turnID))
    }
  }

  public func activeSlotCount() -> Int {
    activeSlots.count
  }

  @discardableResult
  public func post(_ message: SwarmMessage) -> SwarmMessage {
    var list = messagesByTeam[message.teamID] ?? []
    list.append(message)
    messagesByTeam[message.teamID] = list
    broadcast(.posted(message))
    return message
  }

  public func messages(teamID: String, mentioning agentHandle: String? = nil) -> [SwarmMessage] {
    let all = messagesByTeam[teamID] ?? []
    guard let handle = agentHandle else { return all }
    return all.filter { $0.mentions.contains(handle) }
  }

  public func subscribe() -> AsyncStream<SwarmBoardEvent> {
    let id = UUID()
    let (stream, continuation) = AsyncStream<SwarmBoardEvent>.makeStream()
    subscribers[id] = continuation
    continuation.onTermination = { [weak self] _ in
      Task { await self?.removeSubscriber(id) }
    }
    return stream
  }

  private func removeSubscriber(_ id: UUID) {
    subscribers.removeValue(forKey: id)
  }

  private func broadcast(_ event: SwarmBoardEvent) {
    for continuation in subscribers.values {
      continuation.yield(event)
    }
  }
}
