import Foundation

public enum TurnStatus: String, Codable, Sendable, Equatable {
  case running
  case completed
  case stopped
  case failed
}

public enum MessageRole: String, Codable, Sendable, Equatable {
  case user
  case assistant
  case tool
  case system
}

public struct TurnLease: Sendable, Equatable {
  public var turnID: String
  public var threadID: String
  public var sessionID: String
  public var agentID: String
  public var fenceToken: Int64
  public var leaseExpiresAtMs: Int64

  public init(
    turnID: String,
    threadID: String,
    sessionID: String,
    agentID: String,
    fenceToken: Int64,
    leaseExpiresAtMs: Int64
  ) {
    self.turnID = turnID
    self.threadID = threadID
    self.sessionID = sessionID
    self.agentID = agentID
    self.fenceToken = fenceToken
    self.leaseExpiresAtMs = leaseExpiresAtMs
  }
}

public struct StoredMessage: Sendable, Codable, Equatable, Identifiable {
  public var id: String
  public var threadID: String
  public var turnID: String?
  public var role: MessageRole
  public var content: String
  public var createdAtMs: Int64

  public init(
    id: String,
    threadID: String,
    turnID: String?,
    role: MessageRole,
    content: String,
    createdAtMs: Int64
  ) {
    self.id = id
    self.threadID = threadID
    self.turnID = turnID
    self.role = role
    self.content = content
    self.createdAtMs = createdAtMs
  }
}

public enum TurnFenceError: Error, LocalizedError, Sendable, Equatable {
  case sessionBusy(sessionID: String)
  case turnNotFound(turnID: String)
  case staleFence(turnID: String, expected: Int64)
  case leaseExpired(turnID: String)

  public var errorDescription: String? {
    switch self {
    case .sessionBusy(let sessionID):
      return "Session \(sessionID) already has an active running turn."
    case .turnNotFound(let turnID):
      return "Turn \(turnID) was not found."
    case .staleFence(let turnID, let expected):
      return "Turn \(turnID) fence token \(expected) was revoked or superseded."
    case .leaseExpired(let turnID):
      return "Turn \(turnID) lease expired."
    }
  }
}

/// Manages threads, monotonic `fence_token` turn leases, and FTS5 message history in `work.sqlite`.
public actor TurnFenceStore {
  private let db: SQLiteDatabase

  public init(databaseURL: URL) throws {
    self.db = try SQLiteDatabase(url: databaseURL)
    try Self.createSchema(in: db)
  }

  public init(inMemory: Bool = true) throws {
    self.db = try SQLiteDatabase(path: inMemory ? ":memory:" : BrokPaths.defaultPaths.workDatabaseURL.path)
    try Self.createSchema(in: db)
  }

  private static func createSchema(in db: SQLiteDatabase) throws {
    try db.executeScript("""
      CREATE TABLE IF NOT EXISTS threads (
        id TEXT PRIMARY KEY,
        owner_agent_id TEXT NOT NULL,
        created_at_ms INTEGER NOT NULL,
        updated_at_ms INTEGER NOT NULL
      );

      CREATE TABLE IF NOT EXISTS turns (
        id TEXT PRIMARY KEY,
        thread_id TEXT NOT NULL REFERENCES threads(id),
        session_id TEXT NOT NULL,
        agent_id TEXT NOT NULL,
        parent_turn_id TEXT,
        background INTEGER NOT NULL DEFAULT 0,
        prompt TEXT NOT NULL,
        status TEXT NOT NULL CHECK (status IN ('running', 'completed', 'stopped', 'failed')),
        fence_token INTEGER NOT NULL DEFAULT 1,
        lease_expires_at_ms INTEGER NOT NULL,
        outside_action_at_ms INTEGER,
        error TEXT,
        created_at_ms INTEGER NOT NULL,
        finished_at_ms INTEGER
      );

      CREATE UNIQUE INDEX IF NOT EXISTS idx_turns_active_session
        ON turns(session_id) WHERE status = 'running';

      CREATE TABLE IF NOT EXISTS messages (
        id TEXT PRIMARY KEY,
        thread_id TEXT NOT NULL REFERENCES threads(id),
        turn_id TEXT,
        role TEXT NOT NULL CHECK (role IN ('user', 'assistant', 'tool', 'system')),
        content TEXT NOT NULL,
        created_at_ms INTEGER NOT NULL
      );

      CREATE INDEX IF NOT EXISTS idx_messages_thread_time ON messages(thread_id, created_at_ms);

      CREATE VIRTUAL TABLE IF NOT EXISTS messages_fts USING fts5(
        content,
        content='messages',
        content_rowid='rowid'
      );

      CREATE TRIGGER IF NOT EXISTS messages_ai AFTER INSERT ON messages BEGIN
        INSERT INTO messages_fts(rowid, content) VALUES (new.rowid, new.content);
      END;
      CREATE TRIGGER IF NOT EXISTS messages_ad AFTER DELETE ON messages BEGIN
        INSERT INTO messages_fts(messages_fts, rowid, content) VALUES ('delete', old.rowid, old.content);
      END;
      CREATE TRIGGER IF NOT EXISTS messages_au AFTER UPDATE ON messages BEGIN
        INSERT INTO messages_fts(messages_fts, rowid, content) VALUES ('delete', old.rowid, old.content);
        INSERT INTO messages_fts(rowid, content) VALUES (new.rowid, new.content);
      END;
      """)
  }

  public func acquireTurnLease(
    turnID: String = UUID().uuidString,
    threadID: String,
    sessionID: String? = nil,
    agentID: String,
    prompt: String,
    background: Bool = false,
    parentTurnID: String? = nil,
    leaseDurationMs: Int64 = 120_000,
    nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
  ) throws -> TurnLease {
    let resolvedSessionID = sessionID ?? (background ? turnID : threadID)
    return try db.transaction {
      // Ensure thread exists
      try db.execute("""
        INSERT OR IGNORE INTO threads (id, owner_agent_id, created_at_ms, updated_at_ms)
        VALUES (?, ?, ?, ?);
        """, bindings: [.text(threadID), .text(agentID), .integer(nowMs), .integer(nowMs)])

      try db.execute(
        "UPDATE threads SET updated_at_ms = ? WHERE id = ?;",
        bindings: [.integer(nowMs), .text(threadID)]
      )

      let existing = try db.query(
        "SELECT id FROM turns WHERE session_id = ? AND status = 'running' LIMIT 1;",
        bindings: [.text(resolvedSessionID)]
      )
      if !existing.isEmpty {
        throw TurnFenceError.sessionBusy(sessionID: resolvedSessionID)
      }

      let maxRows = try db.query(
        "SELECT COALESCE(MAX(fence_token), 0) AS max_token FROM turns WHERE thread_id = ?;",
        bindings: [.text(threadID)]
      )
      let nextToken = (maxRows.first?["max_token"]?.intValue ?? 0) + 1
      let expiresAt = nowMs + leaseDurationMs

      try db.execute("""
        INSERT INTO turns (
          id, thread_id, session_id, agent_id, parent_turn_id, background,
          prompt, status, fence_token, lease_expires_at_ms, created_at_ms
        ) VALUES (?, ?, ?, ?, ?, ?, ?, 'running', ?, ?, ?);
        """, bindings: [
          .text(turnID),
          .text(threadID),
          .text(resolvedSessionID),
          .text(agentID),
          parentTurnID.map(SQLiteValue.text) ?? .null,
          .integer(background ? 1 : 0),
          .text(prompt),
          .integer(nextToken),
          .integer(expiresAt),
          .integer(nowMs),
        ])

      return TurnLease(
        turnID: turnID,
        threadID: threadID,
        sessionID: resolvedSessionID,
        agentID: agentID,
        fenceToken: nextToken,
        leaseExpiresAtMs: expiresAt
      )
    }
  }

  /// Executes a state mutation only if `turnID` is still `running`, holds the exact `fenceToken`,
  /// and its lease has not expired.
  public func withTurnLock<T: Sendable>(
    turnID: String,
    fenceToken: Int64,
    nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000),
    operation: () throws -> T
  ) throws -> T {
    try db.transaction {
      try validateFence(turnID: turnID, fenceToken: fenceToken, nowMs: nowMs)
      return try operation()
    }
  }

  private func validateFence(turnID: String, fenceToken: Int64, nowMs: Int64) throws {
    let rows = try db.query(
      "SELECT status, fence_token, lease_expires_at_ms FROM turns WHERE id = ? LIMIT 1;",
      bindings: [.text(turnID)]
    )
    guard let row = rows.first else {
      throw TurnFenceError.turnNotFound(turnID: turnID)
    }
    let status = row["status"]?.stringValue ?? ""
    let currentToken = row["fence_token"]?.intValue ?? -1
    let expiresAt = row["lease_expires_at_ms"]?.intValue ?? 0

    guard status == TurnStatus.running.rawValue, currentToken == fenceToken else {
      throw TurnFenceError.staleFence(turnID: turnID, expected: fenceToken)
    }
    if nowMs > expiresAt {
      throw TurnFenceError.leaseExpired(turnID: turnID)
    }
  }

  /// Atomically stops a turn and increments its `fence_token` so any late writes are rejected.
  @discardableResult
  public func revokeTurn(
    turnID: String,
    reason: String? = nil,
    nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
  ) throws -> Int64 {
    try db.transaction {
      let rows = try db.query(
        "SELECT fence_token FROM turns WHERE id = ? LIMIT 1;",
        bindings: [.text(turnID)]
      )
      guard let row = rows.first else {
        throw TurnFenceError.turnNotFound(turnID: turnID)
      }
      let newToken = (row["fence_token"]?.intValue ?? 0) + 1
      try db.execute("""
        UPDATE turns
        SET status = 'stopped', fence_token = ?, error = ?, finished_at_ms = ?
        WHERE id = ?;
        """, bindings: [
          .integer(newToken),
          reason.map(SQLiteValue.text) ?? .null,
          .integer(nowMs),
          .text(turnID),
        ])
      return newToken
    }
  }

  public func finishTurn(
    turnID: String,
    fenceToken: Int64,
    status: TurnStatus,
    error: String? = nil,
    nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
  ) throws {
    try db.transaction {
      try validateFence(turnID: turnID, fenceToken: fenceToken, nowMs: nowMs)
      try db.execute("""
        UPDATE turns
        SET status = ?, error = ?, finished_at_ms = ?
        WHERE id = ? AND fence_token = ?;
        """, bindings: [
          .text(status.rawValue),
          error.map(SQLiteValue.text) ?? .null,
          .integer(nowMs),
          .text(turnID),
          .integer(fenceToken),
        ])
    }
  }

  public func markOutsideActionStarted(
    turnID: String,
    fenceToken: Int64,
    nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
  ) throws {
    try db.transaction {
      try validateFence(turnID: turnID, fenceToken: fenceToken, nowMs: nowMs)
      try db.execute("""
        UPDATE turns
        SET outside_action_at_ms = COALESCE(outside_action_at_ms, ?)
        WHERE id = ? AND fence_token = ?;
        """, bindings: [.integer(nowMs), .text(turnID), .integer(fenceToken)])
    }
  }

  public func hasOutsideActionStarted(turnID: String) throws -> Bool {
    let rows = try db.query(
      "SELECT outside_action_at_ms FROM turns WHERE id = ? LIMIT 1;",
      bindings: [.text(turnID)]
    )
    guard let val = rows.first?["outside_action_at_ms"] else { return false }
    if case .null = val { return false }
    return true
  }

  public func currentFenceToken(turnID: String) throws -> Int64? {
    let rows = try db.query(
      "SELECT fence_token FROM turns WHERE id = ? LIMIT 1;",
      bindings: [.text(turnID)]
    )
    return rows.first?["fence_token"]?.intValue
  }

  /// Appends a user message (no fence required) or a fenced assistant/tool message.
  @discardableResult
  public func appendMessage(
    id: String = UUID().uuidString,
    threadID: String,
    turnID: String?,
    fenceToken: Int64? = nil,
    role: MessageRole,
    content: String,
    nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
  ) throws -> StoredMessage {
    try db.transaction {
      if role != .user {
        guard let turnID, let fenceToken else {
          throw TurnFenceError.staleFence(turnID: turnID ?? "", expected: fenceToken ?? -1)
        }
        try validateFence(turnID: turnID, fenceToken: fenceToken, nowMs: nowMs)
      } else {
        try db.execute("""
          INSERT OR IGNORE INTO threads (id, owner_agent_id, created_at_ms, updated_at_ms)
          VALUES (?, 'brok-main', ?, ?);
          """, bindings: [.text(threadID), .integer(nowMs), .integer(nowMs)])
      }

      try db.execute("""
        INSERT INTO messages (id, thread_id, turn_id, role, content, created_at_ms)
        VALUES (?, ?, ?, ?, ?, ?);
        """, bindings: [
          .text(id),
          .text(threadID),
          turnID.map(SQLiteValue.text) ?? .null,
          .text(role.rawValue),
          .text(content),
          .integer(nowMs),
        ])

      return StoredMessage(
        id: id,
        threadID: threadID,
        turnID: turnID,
        role: role,
        content: content,
        createdAtMs: nowMs
      )
    }
  }

  public func messages(in threadID: String, limit: Int = 200) throws -> [StoredMessage] {
    let rows = try db.query("""
      SELECT id, thread_id, turn_id, role, content, created_at_ms
      FROM messages
      WHERE thread_id = ?
      ORDER BY created_at_ms ASC, rowid ASC
      LIMIT ?;
      """, bindings: [.text(threadID), .integer(Int64(limit))])
    return rows.compactMap(Self.decodeMessage)
  }

  /// Returns ONLY verified `role == 'user'` messages matching the requested IDs.
  /// Used by `MemoryCurator` to enforce the safety invariant that untrusted tool/assistant messages
  /// can never serve as provenance for owner memory.
  public func verifiedUserMessages(ids: [String]) throws -> [StoredMessage] {
    guard !ids.isEmpty else { return [] }
    let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ", ")
    let bindings = ids.map(SQLiteValue.text)
    let rows = try db.query("""
      SELECT id, thread_id, turn_id, role, content, created_at_ms
      FROM messages
      WHERE role = 'user' AND id IN (\(placeholders))
      ORDER BY created_at_ms ASC, rowid ASC;
      """, bindings: bindings)
    return rows.compactMap(Self.decodeMessage)
  }

  public func searchMessages(
    query: String? = nil,
    threadID: String? = nil,
    fromMs: Int64? = nil,
    toMs: Int64? = nil,
    aroundMessageID: String? = nil,
    window: Int = 5,
    limit: Int = 25
  ) throws -> [StoredMessage] {
    if let aroundMessageID {
      let targetRows = try db.query(
        "SELECT rowid, thread_id FROM messages WHERE id = ? LIMIT 1;",
        bindings: [.text(aroundMessageID)]
      )
      guard let targetRow = targetRows.first,
            let centerRowID = targetRow["rowid"]?.intValue,
            let targetThreadID = targetRow["thread_id"]?.stringValue
      else {
        return []
      }
      let rows = try db.query("""
        SELECT id, thread_id, turn_id, role, content, created_at_ms
        FROM messages
        WHERE thread_id = ? AND rowid BETWEEN ? AND ?
        ORDER BY rowid ASC;
        """, bindings: [
          .text(targetThreadID),
          .integer(max(1, centerRowID - Int64(window))),
          .integer(centerRowID + Int64(window)),
        ])
      return rows.compactMap(Self.decodeMessage)
    }

    var clauses: [String] = []
    var bindings: [SQLiteValue] = []
    var joinFTS = false

    if let query = query?.trimmingCharacters(in: .whitespacesAndNewlines), !query.isEmpty {
      joinFTS = true
      clauses.append("messages_fts MATCH ?")
      bindings.append(.text(Self.sanitizeFTSQuery(query)))
    }
    if let threadID {
      clauses.append("m.thread_id = ?")
      bindings.append(.text(threadID))
    }
    if let fromMs {
      clauses.append("m.created_at_ms >= ?")
      bindings.append(.integer(fromMs))
    }
    if let toMs {
      clauses.append("m.created_at_ms <= ?")
      bindings.append(.integer(toMs))
    }

    let whereSQL = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
    let sql: String
    if joinFTS {
      sql = """
        SELECT m.id, m.thread_id, m.turn_id, m.role, m.content, m.created_at_ms
        FROM messages_fts
        JOIN messages m ON m.rowid = messages_fts.rowid
        \(whereSQL)
        ORDER BY bm25(messages_fts), m.created_at_ms DESC
        LIMIT ?;
        """
    } else {
      sql = """
        SELECT m.id, m.thread_id, m.turn_id, m.role, m.content, m.created_at_ms
        FROM messages m
        \(whereSQL)
        ORDER BY m.created_at_ms DESC, m.rowid DESC
        LIMIT ?;
        """
    }
    bindings.append(.integer(Int64(max(1, limit))))
    return try db.query(sql, bindings: bindings).compactMap(Self.decodeMessage)
  }

  public func activeTurnIDs() throws -> [String] {
    let rows = try db.query("SELECT id FROM turns WHERE status = 'running';")
    return rows.compactMap { $0["id"]?.stringValue }
  }

  public static func sanitizeFTSQuery(_ raw: String) -> String {
    let tokens = raw
      .components(separatedBy: CharacterSet.alphanumerics.inverted)
      .filter { !$0.isEmpty }
    if tokens.isEmpty { return "\"\"" }
    return tokens.map { "\"\($0)\"" }.joined(separator: " OR ")
  }

  private static func decodeMessage(_ row: [String: SQLiteValue]) -> StoredMessage? {
    guard let id = row["id"]?.stringValue,
          let threadID = row["thread_id"]?.stringValue,
          let roleRaw = row["role"]?.stringValue,
          let role = MessageRole(rawValue: roleRaw),
          let content = row["content"]?.stringValue,
          let createdAtMs = row["created_at_ms"]?.intValue
    else { return nil }
    return StoredMessage(
      id: id,
      threadID: threadID,
      turnID: row["turn_id"]?.stringValue,
      role: role,
      content: content,
      createdAtMs: createdAtMs
    )
  }
}
