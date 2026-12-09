import Foundation
import SQLite3

/// Durable work ledger for schedules, proactive proposals, and background asks.
/// Enforces unidirectional state-machine transitions via a SQLite trigger:
/// `queued -> started -> finished | failed`, `queued -> missed | dropped`, `started -> missed`.
public actor WorkLedger {
  public enum Kind: String, Codable, CaseIterable, Sendable, Equatable {
    case schedule
    case link
    case ask
    case proposal
  }

  public enum State: String, Codable, CaseIterable, Sendable, Equatable {
    case queued, started, finished, failed, missed, dropped

    public var allowedTargets: Set<State> {
      switch self {
      case .queued: return [.started, .missed, .dropped]
      case .started: return [.finished, .failed, .missed]
      case .finished, .failed, .missed, .dropped: return []
      }
    }

    public var isFinal: Bool { allowedTargets.isEmpty }
  }

  public struct Row: Equatable, Sendable, Identifiable {
    public var id: Int64
    public var kind: Kind
    public var owner: String
    public var dedupeKey: String
    public var payload: String
    public var state: State
    public var attempts: Int
    public var createdAtMs: Int64
    public var dueAtMs: Int64
    public var startedAtMs: Int64?
    public var endedAtMs: Int64?
    public var note: String?
  }

  public struct EnqueueResult: Equatable, Sendable {
    public var row: Row
    public var isNew: Bool
  }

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
      CREATE TABLE IF NOT EXISTS work_ledger (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        kind TEXT NOT NULL CHECK (kind IN ('schedule', 'link', 'ask', 'proposal')),
        owner TEXT NOT NULL,
        dedupe_key TEXT NOT NULL,
        payload TEXT NOT NULL,
        state TEXT NOT NULL DEFAULT 'queued' CHECK (state IN ('queued', 'started', 'finished', 'failed', 'missed', 'dropped')),
        attempts INTEGER NOT NULL DEFAULT 0,
        created_at_ms INTEGER NOT NULL,
        due_at_ms INTEGER NOT NULL,
        started_at_ms INTEGER,
        ended_at_ms INTEGER,
        note TEXT,
        UNIQUE(kind, dedupe_key)
      );

      CREATE TRIGGER IF NOT EXISTS work_ledger_guard_transition
      BEFORE UPDATE OF state ON work_ledger
      BEGIN
        SELECT CASE
          WHEN old.state = 'queued' AND new.state IN ('started', 'missed', 'dropped') THEN 1
          WHEN old.state = 'started' AND new.state IN ('finished', 'failed', 'missed') THEN 1
          ELSE RAISE(ABORT, 'Illegal WorkLedger state transition')
        END;
      END;
      """)
  }

  public func enqueue(
    kind: Kind,
    owner: String,
    dedupeKey: String,
    payload: String,
    dueAtMs: Int64,
    nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
  ) throws -> EnqueueResult {
    try db.transaction {
      try db.execute("""
        INSERT OR IGNORE INTO work_ledger (kind, owner, dedupe_key, payload, state, attempts, created_at_ms, due_at_ms)
        VALUES (?, ?, ?, ?, 'queued', 0, ?, ?);
        """, bindings: [
          .text(kind.rawValue),
          .text(String(owner.prefix(200))),
          .text(String(dedupeKey.prefix(512))),
          .text(String(payload.prefix(16_000))),
          .integer(nowMs),
          .integer(dueAtMs),
        ])
      let isNew = db.changes() == 1
      let rows = try db.query(
        "SELECT * FROM work_ledger WHERE kind = ? AND dedupe_key = ? LIMIT 1;",
        bindings: [.text(kind.rawValue), .text(String(dedupeKey.prefix(512)))]
      )
      guard let first = rows.first, let row = Self.decodeRow(first) else {
        throw SQLiteError.executionFailed(sql: "SELECT work_ledger", code: SQLITE_ERROR, message: "Missing enqueued row")
      }
      return EnqueueResult(row: row, isNew: isNew)
    }
  }

  @discardableResult
  public func transition(
    id: Int64,
    from expected: State,
    to target: State,
    note: String? = nil,
    nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
  ) throws -> Bool {
    guard expected.allowedTargets.contains(target) else {
      throw SQLiteError.executionFailed(
        sql: "UPDATE work_ledger",
        code: SQLITE_CONSTRAINT,
        message: "Illegal WorkLedger state transition \(expected.rawValue) -> \(target.rawValue)"
      )
    }
    let startedExpr = target == .started ? "COALESCE(started_at_ms, ?)" : "started_at_ms"
    let endedExpr = target.isFinal ? "?" : "ended_at_ms"
    let attemptsExpr = target == .started ? "attempts + 1" : "attempts"

    var bindings: [SQLiteValue] = [.text(target.rawValue)]
    if target == .started { bindings.append(.integer(nowMs)) }
    if target.isFinal { bindings.append(.integer(nowMs)) }
    bindings.append(note.map { .text(String($0.prefix(500))) } ?? .null)
    bindings.append(.integer(id))
    bindings.append(.text(expected.rawValue))

    try db.execute("""
      UPDATE work_ledger
      SET state = ?,
          attempts = \(attemptsExpr),
          started_at_ms = \(startedExpr),
          ended_at_ms = \(endedExpr),
          note = COALESCE(?, note)
      WHERE id = ? AND state = ?;
      """, bindings: bindings)
    return db.changes() == 1
  }

  /// Directly executes raw state update (exposed to test the SQLite trigger itself).
  public func forceStateForTesting(id: Int64, to state: State) throws {
    try db.execute(
      "UPDATE work_ledger SET state = ? WHERE id = ?;",
      bindings: [.text(state.rawValue), .integer(id)]
    )
  }

  /// Marks any `started` rows left behind after a crash as `missed` — never auto-retrying uncertain work.
  @discardableResult
  public func recoverAfterLaunch(nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) throws -> Int {
    try db.execute("""
      UPDATE work_ledger
      SET state = 'missed',
          ended_at_ms = ?,
          note = COALESCE(note, 'Interrupted before completion; marked missed on relaunch.')
      WHERE state = 'started';
      """, bindings: [.integer(nowMs)])
    return db.changes()
  }

  public func rows(state: State? = nil, kind: Kind? = nil, limit: Int = 200) throws -> [Row] {
    var clauses: [String] = []
    var bindings: [SQLiteValue] = []
    if let state {
      clauses.append("state = ?")
      bindings.append(.text(state.rawValue))
    }
    if let kind {
      clauses.append("kind = ?")
      bindings.append(.text(kind.rawValue))
    }
    let whereSQL = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
    bindings.append(.integer(Int64(min(200, max(1, limit)))))
    let rows = try db.query(
      "SELECT * FROM work_ledger \(whereSQL) ORDER BY id ASC LIMIT ?;",
      bindings: bindings
    )
    return rows.compactMap(Self.decodeRow)
  }

  private static func decodeRow(_ dict: [String: SQLiteValue]) -> Row? {
    guard let id = dict["id"]?.intValue,
          let kindRaw = dict["kind"]?.stringValue,
          let kind = Kind(rawValue: kindRaw),
          let owner = dict["owner"]?.stringValue,
          let dedupeKey = dict["dedupe_key"]?.stringValue,
          let payload = dict["payload"]?.stringValue,
          let stateRaw = dict["state"]?.stringValue,
          let state = State(rawValue: stateRaw),
          let attempts = dict["attempts"]?.intValue,
          let createdAtMs = dict["created_at_ms"]?.intValue,
          let dueAtMs = dict["due_at_ms"]?.intValue
    else { return nil }
    return Row(
      id: id,
      kind: kind,
      owner: owner,
      dedupeKey: dedupeKey,
      payload: payload,
      state: state,
      attempts: Int(attempts),
      createdAtMs: createdAtMs,
      dueAtMs: dueAtMs,
      startedAtMs: dict["started_at_ms"]?.intValue,
      endedAtMs: dict["ended_at_ms"]?.intValue,
      note: dict["note"]?.stringValue
    )
  }
}
