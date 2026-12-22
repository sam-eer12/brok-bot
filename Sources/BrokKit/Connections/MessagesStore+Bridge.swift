import BrokCore
import Darwin
import Foundation

extension MessagesStore {
  public struct BridgeMessage: Equatable, Sendable {
    public let rowID: Int64
    public let guid: String
    public let chatGUID: String
    public let fromMe: Bool
    public let handle: String
    public let text: String?

    public init(rowID: Int64, guid: String, chatGUID: String, fromMe: Bool, handle: String, text: String?) {
      self.rowID = rowID
      self.guid = guid
      self.chatGUID = chatGUID
      self.fromMe = fromMe
      self.handle = handle
      self.text = text
    }
  }

  /// Returns only direct iMessage chats whose database participant is the exact account handle.
  /// The person still confirms which of these handles belongs to them.
  public static func directChats(at path: String, among guids: [String]) throws -> [Chat] {
    let reader = try BridgeReader(at: path)
    return try guids.prefix(100).compactMap { guid in
      guard let handle = MessagesBridge.directHandle(fromChatGUID: guid),
            let destination = MessagesBridge(chatGUID: guid, selfHandle: handle) else { return nil }
      return try reader.snapshot { try reader.directChat(destination) }
    }
  }

  /// A single-owner, read-only SQLite connection. A replacement or changed chat fails the read.
  public final class BridgeReader {
    private let database: SQLiteDatabase
    private let path: String
    private let device: dev_t
    private let inode: ino_t
    private let hasServiceNameColumn: Bool

    public init(at path: String) throws {
      self.path = path
      let file = try Self.databaseFile(at: path)
      device = file.st_dev
      inode = file.st_ino
      // macOS temp and library locations can have an aliased parent such as /var. Canonicalize
      // only the parent. SQLite still refuses links at the database itself and its sidecars.
      let url = URL(fileURLWithPath: path)
      guard let parent = realpath(url.deletingLastPathComponent().path, nil) else {
        throw BrokError.invalid("Brok could not find the Messages database directory.")
      }
      defer { free(parent) }
      let canonical = String(cString: parent) + "/" + url.lastPathComponent
      let canonicalFile = try Self.databaseFile(at: canonical)
      guard canonicalFile.st_dev == device, canonicalFile.st_ino == inode else {
        throw BrokError.invalid("The Messages database changed before it could be opened.")
      }
      let database = try SQLiteDatabase(path: canonical, readOnly: true, noFollow: true, busyTimeoutMS: 250)
      self.database = database
      try database.execute("PRAGMA trusted_schema = OFF;")
      guard try database.query("PRAGMA trusted_schema;").first?["trusted_schema"]?.intValue == 0 else {
        throw BrokError.invalid("Could not open a protected Messages database session.")
      }
      let columns = (try? database.query("PRAGMA table_info(chat);")) ?? []
      hasServiceNameColumn = columns.contains { $0["name"]?.stringValue == "service_name" }
      try checkIdentity()
    }

    /// Call on enable or resume. Only newer rows can be admitted.
    public func currentMaxRowID(for consent: MessagesBridge) throws -> Int64 {
      try snapshot {
        guard try directChat(consent) != nil else { throw invalidDestination }
        return try database.query("SELECT COALESCE(MAX(ROWID), 0) AS high_water FROM message;")
          .first?["high_water"]?.intValue ?? 0
      }
    }

    /// Reads a bounded page in ROWID order. A failed SQLite step throws before the page is returned.
    public func messagesSince(_ rowID: Int64, for consent: MessagesBridge, limit: Int = 32) throws -> [BridgeMessage] {
      try snapshot {
        guard try directChat(consent) != nil else { throw invalidDestination }
        let rows = try database.query("""
          SELECT m.ROWID AS rowid, m.guid, COALESCE(h.id, '') AS sender,
                 CASE WHEN length(CAST(m.text AS BLOB)) <= 16000 THEN m.text END AS words,
                 CASE WHEN length(m.attributedBody) <= 128000 THEN m.attributedBody END AS body
          FROM chat c
          JOIN chat_message_join j ON j.chat_id = c.ROWID
          JOIN message m ON m.ROWID = j.message_id
          LEFT JOIN handle h ON h.ROWID = m.handle_id
          WHERE c.guid = ? AND m.ROWID > ? AND m.is_from_me = 1 AND m.associated_message_type = 0
          ORDER BY m.ROWID ASC LIMIT ?;
          """, bindings: [.text(consent.chatGUID), .integer(rowID), .integer(Int64(min(max(limit, 1), 64)))])
        return rows.compactMap { row in
          guard let id = row["rowid"]?.intValue else { return nil }
          let words = MessagesStore.text(row["words"]?.stringValue, archived: row["body"]?.dataValue)
          let text = words.flatMap { words -> String? in
            guard words.utf8.count <= 16_000, !words.contains("\0") else { return nil }
            return words.replacingOccurrences(of: "\u{FFFC}", with: "")
          }
          return BridgeMessage(rowID: id, guid: row["guid"]?.stringValue ?? "", chatGUID: consent.chatGUID,
                               fromMe: true, handle: row["sender"]?.stringValue ?? "", text: text)
        }
      }
    }

    private var invalidDestination: BrokError {
      .invalid("The selected iMessage conversation no longer matches the confirmed self-chat.")
    }

    fileprivate func directChat(_ consent: MessagesBridge) throws -> Chat? {
      let serviceColumn = hasServiceNameColumn ? ", c.service_name AS service_name" : ""
      let participants = try database.query("""
        SELECT c.chat_identifier AS identifier, c.display_name AS display_name, h.id AS participant\(serviceColumn)
        FROM chat c JOIN chat_handle_join j ON j.chat_id = c.ROWID
        LEFT JOIN handle h ON h.ROWID = j.handle_id
        WHERE c.guid = ? LIMIT 2;
        """, bindings: [.text(consent.chatGUID)])
      guard participants.count == 1, let row = participants.first,
            let expected = consent.allowedHandles.first.flatMap(MessagesBridge.normalizedHandle),
            row["identifier"]?.stringValue.flatMap(MessagesBridge.normalizedHandle) == expected,
            row["participant"]?.stringValue.flatMap(MessagesBridge.normalizedHandle) == expected
      else { return nil }
      if hasServiceNameColumn, consent.chatGUID.hasPrefix("any;-;"),
         let service = row["service_name"]?.stringValue, !service.isEmpty,
         service.caseInsensitiveCompare("iMessage") != .orderedSame
      {
        return nil
      }
      let display = row["display_name"]?.stringValue
      return Chat(id: consent.chatGUID, name: (display?.isEmpty == false ? display! : expected))
    }

    fileprivate func snapshot<Value>(_ read: () throws -> Value) throws -> Value {
      try checkIdentity()
      try database.execute("BEGIN;")
      defer { try? database.execute("ROLLBACK;") }
      let result = try read()
      try checkIdentity()
      return result
    }

    private func checkIdentity() throws {
      let file = try Self.databaseFile(at: path)
      guard file.st_dev == device, file.st_ino == inode else {
        throw BrokError.invalid("The Messages database changed. Reconfirm the conversation before continuing.")
      }
    }

    private static func databaseFile(at path: String) throws -> stat {
      var file = stat()
      guard lstat(path, &file) == 0, file.st_mode & S_IFMT == S_IFREG else {
        throw BrokError.invalid("Brok could not read the Messages database.")
      }
      for suffix in ["-wal", "-shm"] {
        var sidecar = stat()
        if lstat(path + suffix, &sidecar) == 0 {
          guard sidecar.st_mode & S_IFMT == S_IFREG else {
            throw BrokError.invalid("Brok could not read the Messages database safely.")
          }
        } else if errno != ENOENT {
          throw BrokError.invalid("Brok could not read the Messages database.")
        }
      }
      return file
    }
  }
}
