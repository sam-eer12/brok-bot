import Foundation

public struct HistorySearchRequest: Codable, Equatable, Sendable {
  public var query: String?
  public var threadID: String?
  public var fromMs: Int64?
  public var toMs: Int64?
  public var aroundMessageID: String?
  public var window: Int
  public var cursor: Int
  public var limit: Int

  public init(
    query: String? = nil,
    threadID: String? = nil,
    fromMs: Int64? = nil,
    toMs: Int64? = nil,
    aroundMessageID: String? = nil,
    window: Int = 5,
    cursor: Int = 0,
    limit: Int = 20
  ) {
    self.query = query
    self.threadID = threadID
    self.fromMs = fromMs
    self.toMs = toMs
    self.aroundMessageID = aroundMessageID
    self.window = max(1, window)
    self.cursor = max(0, cursor)
    self.limit = min(100, max(1, limit))
  }
}

public struct HistorySearchResponse: Codable, Equatable, Sendable {
  public var messages: [StoredMessage]
  public var nextCursor: Int?

  public init(messages: [StoredMessage], nextCursor: Int?) {
    self.messages = messages
    self.nextCursor = nextCursor
  }
}

public struct HistorySearchTool: Sendable {
  private let turnStore: TurnFenceStore

  public init(turnStore: TurnFenceStore) {
    self.turnStore = turnStore
  }

  public func search(_ request: HistorySearchRequest) async throws -> HistorySearchResponse {
    let fetchLimit = request.cursor + request.limit + 1
    let all = try await turnStore.searchMessages(
      query: request.query,
      threadID: request.threadID,
      fromMs: request.fromMs,
      toMs: request.toMs,
      aroundMessageID: request.aroundMessageID,
      window: request.window,
      limit: fetchLimit
    )

    guard request.cursor < all.count else {
      return HistorySearchResponse(messages: [], nextCursor: nil)
    }
    let sliceEnd = min(all.count, request.cursor + request.limit)
    let page = Array(all[request.cursor..<sliceEnd])
    let nextCursor = all.count > sliceEnd ? sliceEnd : nil
    return HistorySearchResponse(messages: page, nextCursor: nextCursor)
  }
}
