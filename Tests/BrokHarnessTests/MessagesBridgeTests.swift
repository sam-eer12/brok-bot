import BrokCore
@testable import BrokKit
import Foundation
import Testing

@Suite("Messages bridge admission")
struct MessagesBridgeTests {
  @Test("Consent needs both Messages grants, an allowed direct chat, and readable settings")
  func consent() throws {
    let fixture = try MessagesFixture()
    let settings = GateSettings()
    settings.open(root: fixture.root)
    #expect(MessagesBridge.configuration(defaults: settings) == nil)
    #expect(!MessagesBridge.save(fixture.consent, defaults: settings))
    settings.set(true, forKey: Connections.key(.messages))
    settings.set(true, forKey: Connections.messagesReadKey)
    settings.set([fixture.consent.chatGUID], forKey: Connections.chatsKey)
    #expect(MessagesBridge.save(fixture.consent, defaults: settings))
    #expect(MessagesBridge.configuration(defaults: settings) == fixture.consent)
    #expect(MessagesBridge.configuration(defaults: settings)?.acceptInboundAttachments == false)
    #expect(MessagesBridge.configuration(defaults: settings)?.route == nil)
    settings.set(false, forKey: Connections.messagesReadKey)
    #expect(MessagesBridge.configuration(defaults: settings) == nil)
    let file = fixture.root.appendingPathComponent(GateSettings.path)
    try Data("broken".utf8).write(to: file)
    settings.open(root: fixture.root)
    #expect(settings.unreadable)
    #expect(MessagesBridge.configuration(defaults: settings) == nil)
    #expect(MessagesBridge(chatGUID: "iMessage;+;chat123", selfHandle: "tester@example.com") == nil)
    #expect(MessagesBridge(chatGUID: "any;+;chat123", selfHandle: "tester@example.com") == nil)
    #expect(MessagesBridge(chatGUID: "iMessage;-;+12025550123", selfHandle: "2025550123") == nil)
    #expect(MessagesBridge(chatGUID: "any;-;+12025550123", selfHandle: "+12025550123")?.chatGUID == "any;-;+12025550123")
    #expect(MessagesBridge(chatGUID: "any;-;tester@example.com", selfHandle: "Tester@example.com") != nil)
  }

  @Test("macOS any;-; direct chats are discovered while group and SMS chats stay excluded")
  func anyPrefixDirectChats() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("brok-messages-any-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let database = try SQLiteDatabase(url: root.appendingPathComponent("chat.db"))
    try database.executeScript("""
      CREATE TABLE chat(guid TEXT, chat_identifier TEXT, display_name TEXT, service_name TEXT);
      CREATE TABLE handle(id TEXT);
      CREATE TABLE chat_handle_join(chat_id INTEGER, handle_id INTEGER);
      CREATE TABLE message(guid TEXT, is_from_me INTEGER, handle_id INTEGER, text TEXT, attributedBody BLOB,
                           associated_message_type INTEGER DEFAULT 0);
      CREATE TABLE chat_message_join(chat_id INTEGER, message_id INTEGER);
      INSERT INTO chat VALUES('any;-;+12025550123', '+12025550123', 'Self iMessage', 'iMessage');
      INSERT INTO chat VALUES('any;-;+12025550124', '+12025550124', 'SMS Only', 'SMS');
      INSERT INTO chat VALUES('any;-;+12025550125', '+12025550125', '', 'iMessage');
      INSERT INTO chat VALUES('any;+;group123', 'group123', 'Group', 'iMessage');
      INSERT INTO handle VALUES('+12025550123'), ('+12025550124'), ('+12025550125');
      INSERT INTO chat_handle_join VALUES(1, 1), (2, 2), (3, 3), (4, 1);
      """)
    let found = try MessagesStore.directChats(at: database.path, among: [
      "any;-;+12025550123", "any;-;+12025550124", "any;-;+12025550125", "any;+;group123",
    ])
    #expect(found.map(\.id) == ["any;-;+12025550123", "any;-;+12025550125"])
    #expect(found.last?.name == "+12025550125")
  }

  @Test("Only a new, prefixed self-chat row is accepted and its GUID is never replayed")
  func admissionAndRestart() async throws {
    let fixture = try MessagesFixture()
    let ledger = try BrokKit.WorkLedger(url: fixture.ledgerURL)
    let service = MessagesBridgeService(ledger: ledger)
    _ = try fixture.add("@brok old history")
    try await service.start(at: fixture.path, consent: fixture.consent)
    #expect(try await service.next() == nil)
    _ = try fixture.add("@brok unread incoming text", fromMe: false)
    _ = try fixture.add("@brokish this is a different prefix")
    _ = try fixture.add("Brok › @brok this is a reply")
    _ = try fixture.add("@brok text in a different conversation", chat: 2)
    _ = try fixture.add("@brok text for the wrong handle", handle: 2)
    let guid = try fixture.add("@brok\n Summarize my notes.")
    #expect(try await service.next()?.command == .prompt("Summarize my notes."))
    #expect(try await service.next() == nil)
    #expect(try ledger.queued().map(\.payload) == ["7"])

    await service.stop()
    _ = try fixture.add("@brok sent while disabled")
    #expect(try await service.next() == nil)
    let reopened = try BrokKit.WorkLedger(url: fixture.ledgerURL)
    let resumed = MessagesBridgeService(ledger: reopened)
    try await resumed.start(at: fixture.path, consent: fixture.consent)
    _ = try fixture.add("@brok duplicate row", guid: guid.uppercased())
    #expect(try await resumed.next() == nil)
    _ = try fixture.add("/stop")
    #expect(try await resumed.next()?.command == .stop)
  }

  @Test("The rolling cap survives restart and applies only to prompts")
  func quota() async throws {
    let fixture = try MessagesFixture()
    let original = MessagesBridgeService(ledger: try BrokKit.WorkLedger(url: fixture.ledgerURL))
    try await original.start(at: fixture.path, consent: fixture.consent)
    let now = Date(timeIntervalSince1970: 2_000_000)
    for index in 1...15 {
      _ = try fixture.add("@brok request \(index)")
      #expect(try await original.next(now: now)?.command == .prompt("request \(index)"))
    }
    await original.stop()
    let resumed = MessagesBridgeService(ledger: try BrokKit.WorkLedger(url: fixture.ledgerURL))
    try await resumed.start(at: fixture.path, consent: fixture.consent)
    let sixteenth = try fixture.add("@brok request 16")
    #expect(try await resumed.next(now: now.addingTimeInterval(3599)) == nil)
    _ = try fixture.add("@brok /stop")
    #expect(try await resumed.next(now: now.addingTimeInterval(3599))?.command == .stop)
    _ = try fixture.add("@brok repeated request", guid: sixteenth)
    _ = try fixture.add("@brok next hour")
    #expect(try await resumed.next(now: now.addingTimeInterval(3600))?.command == .prompt("next hour"))
    #expect(try await resumed.next(now: now.addingTimeInterval(3600)) == nil)
  }

  @Test("A participant change, symbolic link, or replacement database ends the read")
  func invalidDestination() throws {
    let fixture = try MessagesFixture()
    let reader = try MessagesStore.BridgeReader(at: fixture.path)
    #expect(try MessagesStore.directChats(at: fixture.path, among: [fixture.consent.chatGUID]).count == 1)
    try fixture.database.execute("INSERT INTO chat_handle_join VALUES(1, 2);")
    #expect(throws: (any Error).self) { try reader.messagesSince(0, for: fixture.consent) }
    try fixture.database.execute("DELETE FROM chat_handle_join WHERE chat_id = 1 AND handle_id = 2;")
    let link = fixture.root.appendingPathComponent("chat-link.db")
    try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: fixture.path)
    #expect(throws: (any Error).self) { try MessagesStore.BridgeReader(at: link.path) }
    try FileManager.default.moveItem(atPath: fixture.path, toPath: fixture.path + ".previous")
    try Data().write(to: URL(fileURLWithPath: fixture.path))
    #expect(throws: (any Error).self) { try reader.messagesSince(0, for: fixture.consent) }
  }

  @Test("Archived message bodies return text only when the bounded string is complete")
  func archivedBody() {
    let marker = Data("NSString".utf8)
    #expect(MessagesStore.text(nil, archived: marker + Data([0x2B, 3, 0x61, 0x62, 0x63])) == "abc")
    #expect(MessagesStore.text(nil, archived: marker + Data([0x2B, 0x81, 0xFF, 0xFF, 0x61])) == nil)
    #expect(MessagesStore.text(nil, archived: Data(repeating: 0x61, count: 128_000)) == nil)
  }

  @MainActor
  @Test("The database watcher wakes on a WAL write and stops delivering when disabled")
  func wakeups() async throws {
    let fixture = try MessagesFixture()
    let watcher = MessagesBridgeWakeups()
    var wakes = 0
    watcher.start(database: fixture.path) { wakes += 1 }
    defer { watcher.stop() }
    _ = try fixture.add("@brok wake")
    for _ in 0..<20 where wakes == 0 { try await Task.sleep(for: .milliseconds(50)) }
    #expect(wakes > 0)
    watcher.stop()
    let stopped = wakes
    _ = try fixture.add("@brok while off")
    try await Task.sleep(for: .milliseconds(300))
    #expect(wakes == stopped)
  }

  @Test("Staged files expire, stay bound to one chat, and refuse changed bytes")
  func staging() async throws {
    let fixture = try MessagesFixture()
    let staging = MessagesBridgeFiles(attachmentRoot: fixture.root)
    let file = fixture.root.appendingPathComponent("sample.pdf")
    let data = Data("%PDF-1.4\n%%EOF\n".utf8)
    try data.write(to: file)
    let start = Date(timeIntervalSince1970: 2_000_000)
    let saved = try await staging.stage(choice: file, for: fixture.consent, now: start)
    let privateURL = try #require(await staging.verifiedURL(saved.id, for: fixture.consent, now: start))
    #expect(try Data(contentsOf: privateURL) == data)
    #expect(try FileManager.default.attributesOfItem(atPath: privateURL.path)[.posixPermissions] as? Int == 0o600)
    let other = try #require(MessagesBridge(chatGUID: "iMessage;-;other@example.com", selfHandle: "other@example.com"))
    #expect(await staging.verifiedURL(saved.id, for: other, now: start) == nil)
    try Data("%PDF-1.5\n%%EOF\n".utf8).write(to: privateURL)
    #expect(await staging.verifiedURL(saved.id, for: fixture.consent, now: start) == nil)
    #expect(!FileManager.default.fileExists(atPath: privateURL.path))
    let expires = try await staging.stage(choice: file, for: fixture.consent, now: start)
    #expect(await staging.verifiedURL(expires.id, for: fixture.consent, now: start.addingTimeInterval(3600)) == nil)
    #expect(try Data(contentsOf: file) == data)

    let alternateRoot = fixture.root.appendingPathComponent("other-store")
    try FileManager.default.createDirectory(at: alternateRoot, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      at: alternateRoot.appendingPathComponent("messages-bridge"),
      withDestinationURL: fixture.root.appendingPathComponent("messages-bridge"))
    let aliased = MessagesBridgeFiles(attachmentRoot: alternateRoot)
    await #expect(throws: (any Error).self) {
      try await aliased.stage(choice: file, for: fixture.consent, now: start)
    }
  }

  @Test("Inbound files require opt-in and cannot follow aliases outside Attachments")
  func inboundStaging() async throws {
    let fixture = try MessagesFixture()
    let staging = MessagesBridgeFiles(attachmentRoot: fixture.root)
    let attachments = fixture.root.appendingPathComponent("Attachments")
    let folder = attachments.appendingPathComponent("nested")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appendingPathComponent("photo.png")
    let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a1foAAAAASUVORK5CYII="))
    try png.write(to: file)
    let length = Int64(png.count)
    let optedIn = try #require(MessagesBridge(chatGUID: fixture.consent.chatGUID, selfHandle: "tester@example.com",
                                             acceptInboundAttachments: true))
    await #expect(throws: (any Error).self) {
      try await staging.stage(inbound: "nested/photo.png", beneath: attachments, declaredSize: length, for: fixture.consent)
    }
    await #expect(throws: (any Error).self) {
      try await staging.stage(inbound: "nested/photo.png", beneath: attachments, declaredSize: length - 1, for: optedIn)
    }
    let alias = attachments.appendingPathComponent("alias")
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: folder)
    for path in ["alias/photo.png", "nested/../nested/photo.png"] {
      await #expect(throws: (any Error).self) {
        try await staging.stage(inbound: path, beneath: attachments, declaredSize: length, for: optedIn)
      }
    }
    let staged = try await staging.stage(inbound: "nested/photo.png", beneath: attachments, declaredSize: length, for: optedIn)
    #expect(staged.name == "photo.jpg")
    let stagedURL = try #require(await staging.verifiedURL(staged.id, for: optedIn))
    #expect(FileKinds.signatureMatches(ext: "jpg", head: try Data(contentsOf: stagedURL).prefix(1024)) == true)
    await staging.clear()
    #expect(!FileManager.default.fileExists(atPath: stagedURL.path))
    #expect(try Data(contentsOf: file) == png)
  }
}

private final class MessagesFixture {
  let root: URL
  let database: SQLiteDatabase
  let consent: MessagesBridge
  var path: String { database.path }
  var ledgerURL: URL { root.appendingPathComponent("work.sqlite") }

  init() throws {
    root = FileManager.default.temporaryDirectory.appendingPathComponent("brok-messages-test-" + UUID().uuidString)
    database = try SQLiteDatabase(url: root.appendingPathComponent("chat.db"))
    consent = try #require(MessagesBridge(chatGUID: "iMessage;-;tester@example.com", selfHandle: "Tester@example.com"))
    try database.executeScript("""
      CREATE TABLE chat(guid TEXT, chat_identifier TEXT, display_name TEXT);
      CREATE TABLE handle(id TEXT);
      CREATE TABLE chat_handle_join(chat_id INTEGER, handle_id INTEGER);
      CREATE TABLE message(guid TEXT, is_from_me INTEGER, handle_id INTEGER, text TEXT, attributedBody BLOB,
                           associated_message_type INTEGER DEFAULT 0);
      CREATE TABLE chat_message_join(chat_id INTEGER, message_id INTEGER);
      INSERT INTO chat VALUES('iMessage;-;tester@example.com', 'tester@example.com', 'Self');
      INSERT INTO chat VALUES('iMessage;-;other@example.com', 'other@example.com', 'Other');
      INSERT INTO handle VALUES('tester@example.com'), ('other@example.com');
      INSERT INTO chat_handle_join VALUES(1, 1), (2, 2);
      """)
  }

  deinit { try? FileManager.default.removeItem(at: root) }

  func add(_ text: String, fromMe: Bool = true, chat: Int64 = 1, handle: Int64 = 0,
           guid: String = UUID().uuidString) throws -> String {
    try database.transaction {
      try database.execute("INSERT INTO message(guid, is_from_me, handle_id, text) VALUES(?, ?, ?, ?);",
        bindings: [.text(guid), .integer(fromMe ? 1 : 0), .integer(handle), .text(text)])
      try database.execute("INSERT INTO chat_message_join VALUES(?, last_insert_rowid());", bindings: [.integer(chat)])
    }
    return guid
  }
}
