import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum SQLiteValue: Sendable, Equatable {
  case null
  case integer(Int64)
  case real(Double)
  case text(String)
  case blob(Data)

  public var stringValue: String? {
    if case .text(let value) = self { return value }
    return nil
  }

  public var intValue: Int64? {
    if case .integer(let value) = self { return value }
    return nil
  }

  public var doubleValue: Double? {
    switch self {
    case .real(let value): return value
    case .integer(let value): return Double(value)
    default: return nil
    }
  }

  public var dataValue: Data? {
    if case .blob(let value) = self { return value }
    return nil
  }
}

public enum SQLiteError: Error, LocalizedError, Sendable {
  case openFailed(path: String, message: String)
  case prepareFailed(sql: String, message: String)
  case executionFailed(sql: String, code: Int32, message: String)

  public var errorDescription: String? {
    switch self {
    case .openFailed(let path, let message):
      return "Failed to open SQLite database at \(path): \(message)"
    case .prepareFailed(let sql, let message):
      return "SQLite prepare failed (\(message)) for: \(sql)"
    case .executionFailed(let sql, let code, let message):
      return "SQLite error \(code) (\(message)) for: \(sql)"
    }
  }
}

/// Lightweight, single-owner wrapper over C `SQLite3`.
/// Designed to live exclusively inside an `actor` so all database access is serialized.
public final class SQLiteDatabase {
  private var handle: OpaquePointer?
  public let path: String

  public init(path: String, readOnly: Bool = false, noFollow: Bool = false, busyTimeoutMS: Int32 = 5_000) throws {
    self.path = path
    if path != ":memory:", !readOnly {
      let url = URL(fileURLWithPath: path)
      let parent = url.deletingLastPathComponent()
      try FileManager.default.createDirectory(
        at: parent,
        withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700]
      )
    }

    var db: OpaquePointer?
    let flags = readOnly
      ? (SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX)
      : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX)

    let rc = sqlite3_open_v2(path, &db, flags | (noFollow ? SQLITE_OPEN_NOFOLLOW : 0), nil)
    if rc != SQLITE_OK {
      let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown error"
      if let db { sqlite3_close_v2(db) }
      throw SQLiteError.openFailed(path: path, message: msg)
    }
    self.handle = db

    if !readOnly {
      if path != ":memory:" {
        try execute("PRAGMA journal_mode = WAL;")
      }
      try execute("PRAGMA foreign_keys = ON;")
    }
    sqlite3_busy_timeout(db, max(0, busyTimeoutMS))
  }

  public convenience init(url: URL, readOnly: Bool = false) throws {
    try self.init(path: url.path, readOnly: readOnly)
  }

  deinit {
    if let handle {
      sqlite3_close_v2(handle)
    }
  }

  public func execute(_ sql: String, bindings: [SQLiteValue] = []) throws {
    guard let db = handle else {
      throw SQLiteError.executionFailed(sql: sql, code: SQLITE_MISUSE, message: "Database closed")
    }
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
      throw SQLiteError.prepareFailed(sql: sql, message: String(cString: sqlite3_errmsg(db)))
    }
    defer { sqlite3_finalize(stmt) }

    try bind(bindings, to: stmt, db: db, sql: sql)

    let rc = sqlite3_step(stmt)
    if rc != SQLITE_DONE && rc != SQLITE_ROW {
      throw SQLiteError.executionFailed(sql: sql, code: rc, message: String(cString: sqlite3_errmsg(db)))
    }
  }

  /// Executes a multi-statement SQL script (e.g., DDL migrations with triggers).
  public func executeScript(_ sql: String) throws {
    guard let db = handle else {
      throw SQLiteError.executionFailed(sql: sql, code: SQLITE_MISUSE, message: "Database closed")
    }
    var errMsg: UnsafeMutablePointer<CChar>?
    let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
    if rc != SQLITE_OK {
      let msg = errMsg.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
      if let errMsg { sqlite3_free(errMsg) }
      throw SQLiteError.executionFailed(sql: sql, code: rc, message: msg)
    }
  }

  public func query(_ sql: String, bindings: [SQLiteValue] = []) throws -> [[String: SQLiteValue]] {
    guard let db = handle else {
      throw SQLiteError.executionFailed(sql: sql, code: SQLITE_MISUSE, message: "Database closed")
    }
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
      throw SQLiteError.prepareFailed(sql: sql, message: String(cString: sqlite3_errmsg(db)))
    }
    defer { sqlite3_finalize(stmt) }

    try bind(bindings, to: stmt, db: db, sql: sql)

    let colCount = sqlite3_column_count(stmt)
    var rows: [[String: SQLiteValue]] = []

    while true {
      let rc = sqlite3_step(stmt)
      if rc == SQLITE_ROW {
        var row: [String: SQLiteValue] = [:]
        row.reserveCapacity(Int(colCount))
        for i in 0..<colCount {
          let name = String(cString: sqlite3_column_name(stmt, i))
          let colType = sqlite3_column_type(stmt, i)
          let value: SQLiteValue
          switch colType {
          case SQLITE_NULL:
            value = .null
          case SQLITE_INTEGER:
            value = .integer(sqlite3_column_int64(stmt, i))
          case SQLITE_FLOAT:
            value = .real(sqlite3_column_double(stmt, i))
          case SQLITE_TEXT:
            if let cStr = sqlite3_column_text(stmt, i) {
              value = .text(String(cString: cStr))
            } else {
              value = .text("")
            }
          case SQLITE_BLOB:
            let bytes = sqlite3_column_bytes(stmt, i)
            if let ptr = sqlite3_column_blob(stmt, i), bytes > 0 {
              value = .blob(Data(bytes: ptr, count: Int(bytes)))
            } else {
              value = .blob(Data())
            }
          default:
            value = .null
          }
          row[name] = value
        }
        rows.append(row)
      } else if rc == SQLITE_DONE {
        break
      } else {
        throw SQLiteError.executionFailed(sql: sql, code: rc, message: String(cString: sqlite3_errmsg(db)))
      }
    }
    return rows
  }

  public func transaction<T>(_ body: () throws -> T) throws -> T {
    try execute("BEGIN IMMEDIATE;")
    do {
      let result = try body()
      try execute("COMMIT;")
      return result
    } catch {
      try? execute("ROLLBACK;")
      throw error
    }
  }

  public func changes() -> Int {
    guard let handle else { return 0 }
    return Int(sqlite3_changes(handle))
  }

  private func bind(_ bindings: [SQLiteValue], to stmt: OpaquePointer?, db: OpaquePointer, sql: String) throws {
    for (idx, value) in bindings.enumerated() {
      let paramIndex = Int32(idx + 1)
      let rc: Int32
      switch value {
      case .null:
        rc = sqlite3_bind_null(stmt, paramIndex)
      case .integer(let intVal):
        rc = sqlite3_bind_int64(stmt, paramIndex, intVal)
      case .real(let doubleVal):
        rc = sqlite3_bind_double(stmt, paramIndex, doubleVal)
      case .text(let strVal):
        rc = sqlite3_bind_text(stmt, paramIndex, strVal, -1, sqliteTransient)
      case .blob(let dataVal):
        if dataVal.isEmpty {
          rc = sqlite3_bind_zeroblob(stmt, paramIndex, 0)
        } else {
          rc = dataVal.withUnsafeBytes { rawBuf in
            sqlite3_bind_blob(stmt, paramIndex, rawBuf.baseAddress, Int32(dataVal.count), sqliteTransient)
          }
        }
      }
      if rc != SQLITE_OK {
        throw SQLiteError.executionFailed(sql: sql, code: rc, message: String(cString: sqlite3_errmsg(db)))
      }
    }
  }
}
