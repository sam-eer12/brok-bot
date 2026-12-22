import BrokCore
import BrokEngines
import EventKit
import Foundation

public enum NativeConnectorError: Error, LocalizedError, Sendable {
  case permissionDenied(String)
  case pathOutsideGrantedFolders(String)
  case invalidArguments(String)
  case processFailed(String)

  public var errorDescription: String? {
    switch self {
    case .permissionDenied(let msg): return "macOS permission required: \(msg)"
    case .pathOutsideGrantedFolders(let path): return "Path '\(path)' is outside granted folders."
    case .invalidArguments(let msg): return "Invalid connector arguments: \(msg)"
    case .processFailed(let msg): return "macOS bridge error: \(msg)"
    }
  }
}

/// Native EventKit bridge for macOS Calendar and Reminders.
public actor NativeCalendarRemindersBridge {
  private struct ReminderSnapshot: Sendable {
    let id: String
    let title: String
    let completed: Bool
    let list: String
  }

  private final class EventStoreBox: @unchecked Sendable {
    let store = EKEventStore()

    func requestEventsAccess() async throws -> Bool {
      try await store.requestFullAccessToEvents()
    }

    func requestRemindersAccess() async throws -> Bool {
      try await store.requestFullAccessToReminders()
    }

    func fetchReminders() async -> [ReminderSnapshot] {
      let predicate = store.predicateForReminders(in: nil)
      return await withCheckedContinuation { cont in
        store.fetchReminders(matching: predicate) { result in
          let mapped = (result ?? []).map { item in
            ReminderSnapshot(
              id: item.calendarItemIdentifier,
              title: item.title ?? "",
              completed: item.isCompleted,
              list: item.calendar?.title ?? ""
            )
          }
          cont.resume(returning: mapped)
        }
      }
    }
  }

  private let storeBox = EventStoreBox()
  private var store: EKEventStore { storeBox.store }

  public init() {}

  public func listUpcomingEvents(daysAhead: Int = 7) async throws -> UntrustedToolOutput {
    let granted = try await storeBox.requestEventsAccess()
    guard granted else {
      throw NativeConnectorError.permissionDenied("Grant Calendar access in System Settings › Privacy & Security.")
    }
    let start = Date()
    let end = Calendar.current.date(byAdding: .day, value: max(1, daysAhead), to: start) ?? start.addingTimeInterval(7 * 86400)
    let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
    let events = store.events(matching: predicate)
    let iso = ISO8601DateFormatter()
    let payload: [[String: Any]] = events.prefix(50).map { ev in
      [
        "id": ev.eventIdentifier ?? "",
        "title": ev.title ?? "",
        "start": iso.string(from: ev.startDate),
        "end": iso.string(from: ev.endDate),
        "location": ev.location ?? "",
        "calendar": ev.calendar?.title ?? "",
      ]
    }
    let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    return UntrustedToolOutput(source: "macos:calendar", content: String(decoding: data, as: UTF8.self), mimeType: "application/json")
  }

  public func createEvent(title: String, startISO: String, endISO: String, notes: String? = nil) async throws -> UntrustedToolOutput {
    let granted = try await storeBox.requestEventsAccess()
    guard granted else {
      throw NativeConnectorError.permissionDenied("Grant Calendar access in System Settings › Privacy & Security.")
    }
    let iso = ISO8601DateFormatter()
    guard let startDate = iso.date(from: startISO), let endDate = iso.date(from: endISO) else {
      throw NativeConnectorError.invalidArguments("Expected ISO-8601 start and end timestamps.")
    }
    let event = EKEvent(eventStore: store)
    event.title = title
    event.startDate = startDate
    event.endDate = endDate
    event.notes = notes
    event.calendar = store.defaultCalendarForNewEvents
    try store.save(event, span: .thisEvent)
    return UntrustedToolOutput(source: "macos:calendar", content: "Created event '\(title)' (\(event.eventIdentifier ?? "")).", isExternalUntrusted: false)
  }

  public func listReminders(includeCompleted: Bool = false) async throws -> UntrustedToolOutput {
    let granted = try await storeBox.requestRemindersAccess()
    guard granted else {
      throw NativeConnectorError.permissionDenied("Grant Reminders access in System Settings › Privacy & Security.")
    }
    let reminders = await storeBox.fetchReminders()
    let filtered = includeCompleted ? reminders : reminders.filter { !$0.completed }
    let payload: [[String: Any]] = filtered.prefix(50).map { item in
      [
        "id": item.id,
        "title": item.title,
        "completed": item.completed,
        "list": item.list,
      ]
    }
    let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    return UntrustedToolOutput(source: "macos:reminders", content: String(decoding: data, as: UTF8.self), mimeType: "application/json")
  }

  public func createReminder(title: String, notes: String? = nil) async throws -> UntrustedToolOutput {
    let granted = try await storeBox.requestRemindersAccess()
    guard granted else {
      throw NativeConnectorError.permissionDenied("Grant Reminders access in System Settings › Privacy & Security.")
    }
    let reminder = EKReminder(eventStore: store)
    reminder.title = title
    reminder.notes = notes
    reminder.calendar = store.defaultCalendarForNewReminders()
    try store.save(reminder, commit: true)
    return UntrustedToolOutput(source: "macos:reminders", content: "Created reminder '\(title)'.", isExternalUntrusted: false)
  }
}

/// Native macOS Mail bridge via `osascript` using parameterized `on run argv` (preventing AppleScript injection).
public actor NativeMailBridge {
  public init() {}

  public func listInbox(limit: Int = 15) throws -> UntrustedToolOutput {
    let script = """
    on run argv
      set maxCount to (item 1 of argv) as integer
      tell application "Mail"
        set outText to ""
        set msgs to messages 1 thru (my minVal(maxCount, count of messages of inbox)) of inbox
        repeat with m in msgs
          set outText to outText & (subject of m) & " | " & (sender of m) & " | " & ((date received of m) as string) & linefeed
        end repeat
        return outText
      end tell
    end run
    on minVal(a, b)
      if a < b then return a
      return b
    end minVal
    """
    let out = try Self.runAppleScript(script, arguments: [String(max(1, min(50, limit)))])
    return UntrustedToolOutput(source: "macos:mail", content: out)
  }

  public func sendMail(to recipient: String, subject: String, body: String) throws -> UntrustedToolOutput {
    guard Self.isEmailAddress(recipient) else { throw NativeConnectorError.invalidArguments("Expected one email address.") }
    let script = """
    on run argv
      set toAddr to item 1 of argv
      set subj to item 2 of argv
      set msgBody to item 3 of argv
      tell application "Mail"
        set newMsg to make new outgoing message with properties {subject:subj, content:msgBody, visible:false}
        tell newMsg
          make new to recipient at end of to recipients with properties {address:toAddr}
          send
        end tell
      end tell
      return "sent"
    end run
    """
    _ = try Self.runAppleScript(script, arguments: [recipient, subject, body])
    return UntrustedToolOutput(source: "macos:mail", content: "Sent email to \(recipient).", isExternalUntrusted: false)
  }

  fileprivate static func isEmailAddress(_ value: String) -> Bool {
    !value.contains(where: { $0.isNewline || $0.isWhitespace || $0 == "\0" })
      && value.range(of: #"^[^\s@,;<>"()]+@[^\s@,;<>"()]+\.[^\s@,;<>"()]+$"#, options: .regularExpression) != nil
  }

  static func runAppleScript(_ script: String, arguments: [String]) throws -> String {
    guard !arguments.contains(where: { $0.contains("\0") }) else {
      throw NativeConnectorError.invalidArguments("Script arguments cannot contain NUL.")
    }
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    proc.arguments = ["-e", script, "--"] + arguments
    let stdout = Pipe()
    let stderr = Pipe()
    proc.standardOutput = stdout
    proc.standardError = stderr
    try proc.run()
    proc.waitUntilExit()
    let out = String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    let err = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    guard proc.terminationStatus == 0 else {
      throw NativeConnectorError.processFailed(err.isEmpty ? "osascript exited \(proc.terminationStatus)" : err)
    }
    return out
  }
}

/// Native macOS Messages (iMessage) bridge: read-only SQLite access to `~/Library/Messages/chat.db`
/// and parameterized `osascript` send.
public actor NativeMessagesBridge {
  private let chatDBURL: URL

  public init(chatDBURL: URL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Messages/chat.db")) {
    self.chatDBURL = chatDBURL
  }

  public func listRecentMessages(limit: Int = 20) throws -> UntrustedToolOutput {
    guard FileManager.default.isReadableFile(atPath: chatDBURL.path) else {
      throw NativeConnectorError.permissionDenied("Grant Full Disk Access to read Messages history.")
    }
    let db = try SQLiteDatabase(url: chatDBURL, readOnly: true)
    let rows = try db.query("""
      SELECT m.guid, COALESCE(m.text, '') AS text, m.is_from_me, COALESCE(h.id, '') AS handle_id, m.date
      FROM message m
      LEFT JOIN handle h ON h.rowid = m.handle_id
      WHERE m.text IS NOT NULL AND m.text != ''
      ORDER BY m.date DESC
      LIMIT ?;
      """, bindings: [.integer(Int64(max(1, min(50, limit))))])

    let payload: [[String: Any]] = rows.map { r in
      [
        "guid": r["guid"]?.stringValue ?? "",
        "handle": r["handle_id"]?.stringValue ?? "",
        "isFromMe": (r["is_from_me"]?.intValue ?? 0) == 1,
        "text": r["text"]?.stringValue ?? "",
      ]
    }
    let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    return UntrustedToolOutput(source: "macos:imessage", content: String(decoding: data, as: UTF8.self), mimeType: "application/json")
  }

  public func sendMessage(to handle: String, text: String) throws -> UntrustedToolOutput {
    let target = handle.trimmingCharacters(in: .whitespacesAndNewlines)
    let recipient: String
    if NativeMailBridge.isEmailAddress(target) {
      recipient = target
    } else {
      let digits = target.filter(\.isNumber)
      guard target.range(of: #"^\+?[0-9 ().-]+$"#, options: .regularExpression) != nil, (3...15).contains(digits.count)
      else { throw NativeConnectorError.invalidArguments("Expected one phone number or email address.") }
      recipient = (target.hasPrefix("+") ? "+" : "") + digits
    }
    let script = """
    on run argv
      set targetHandle to item 1 of argv
      set msgText to item 2 of argv
      tell application "Messages"
        set targetService to 1st account whose service type = iMessage
        set targetBuddy to participant targetHandle of targetService
        send msgText to targetBuddy
      end tell
      return "sent"
    end run
    """
    _ = try NativeMailBridge.runAppleScript(script, arguments: [recipient, text])
    return UntrustedToolOutput(source: "macos:imessage", content: "Sent iMessage to \(recipient).", isExternalUntrusted: false)
  }
}

/// Finder Local Files bridge confined strictly to explicitly granted folder roots.
public actor NativeLocalFilesBridge {
  private var grantedRoots: [URL]

  public init(grantedRoots: [URL] = []) {
    self.grantedRoots = grantedRoots.map { $0.standardizedFileURL.resolvingSymlinksInPath() }
  }

  public func grantFolder(_ url: URL) {
    let normalized = url.standardizedFileURL.resolvingSymlinksInPath()
    if !grantedRoots.contains(normalized) {
      grantedRoots.append(normalized)
    }
  }

  public func listDirectory(path: String) throws -> UntrustedToolOutput {
    let dirURL = try resolveGrantedURL(path)
    let items = try FileManager.default.contentsOfDirectory(
      at: dirURL,
      includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey],
      options: [.skipsHiddenFiles]
    )
    let names = items.map { $0.lastPathComponent }.sorted()
    return UntrustedToolOutput(source: "macos:local-files", content: names.joined(separator: "\n"))
  }

  public func readFile(path: String, maxBytes: Int = 65_536) throws -> UntrustedToolOutput {
    let fileURL = try resolveGrantedURL(path)
    let data = try Data(contentsOf: fileURL)
    let sliced = data.prefix(maxBytes)
    return UntrustedToolOutput(source: "macos:local-files:\(fileURL.lastPathComponent)", content: String(decoding: sliced, as: UTF8.self))
  }

  public func writeFile(path: String, content: String) throws -> UntrustedToolOutput {
    let fileURL = try resolveGrantedURL(path)
    try content.write(to: fileURL, atomically: true, encoding: .utf8)
    return UntrustedToolOutput(source: "macos:local-files", content: "Wrote \(content.utf8.count) bytes to \(fileURL.path)", isExternalUntrusted: false)
  }

  public func resolveGrantedURL(_ rawPath: String) throws -> URL {
    guard !grantedRoots.isEmpty else {
      throw NativeConnectorError.pathOutsideGrantedFolders(rawPath)
    }
    let resolved = URL(fileURLWithPath: rawPath).standardizedFileURL.resolvingSymlinksInPath()
    let allowed = grantedRoots.contains { root in
      resolved.path == root.path || resolved.path.hasPrefix(root.path + "/")
    }
    guard allowed else {
      throw NativeConnectorError.pathOutsideGrantedFolders(resolved.path)
    }
    return resolved
  }
}

/// Registers all native macOS app bridges into `ToolCatalog` and `BrokToolDispatcher`.
public enum NativeMacConnectorSuite {
  public static func register(
    into catalog: ToolCatalog,
    dispatcher: BrokToolDispatcher,
    calendar: NativeCalendarRemindersBridge = NativeCalendarRemindersBridge(),
    mail: NativeMailBridge = NativeMailBridge(),
    messages: NativeMessagesBridge = NativeMessagesBridge(),
    localFiles: NativeLocalFilesBridge = NativeLocalFilesBridge()
  ) async {
    let connectors = [
      ConnectorDescriptor(id: "mail", name: "macOS Mail", kind: .nativeMacOS, isConnected: true),
      ConnectorDescriptor(id: "calendar", name: "macOS Calendar", kind: .nativeMacOS, isConnected: true),
      ConnectorDescriptor(id: "reminders", name: "macOS Reminders", kind: .nativeMacOS, isConnected: true),
      ConnectorDescriptor(id: "imessage", name: "macOS Messages", kind: .nativeMacOS, isConnected: true),
      ConnectorDescriptor(id: "local-files", name: "Local Files", kind: .nativeMacOS, isConnected: true),
    ]
    for conn in connectors {
      await catalog.registerConnector(conn)
    }

    let definitions: [ToolDefinition] = [
      ToolDefinition(name: "calendar_list_events", serverID: "calendar", description: "List upcoming macOS Calendar events.", risk: .readOnly),
      ToolDefinition(name: "calendar_create_event", serverID: "calendar", description: "Create a macOS Calendar event.", risk: .externalCommit),
      ToolDefinition(name: "reminders_list", serverID: "reminders", description: "List macOS Reminders.", risk: .readOnly),
      ToolDefinition(name: "reminders_create", serverID: "reminders", description: "Create a macOS Reminder.", risk: .externalCommit),
      ToolDefinition(name: "mail_list_inbox", serverID: "mail", description: "Read recent macOS Mail inbox subjects.", risk: .readOnly),
      ToolDefinition(name: "mail_send", serverID: "mail", description: "Send an email via macOS Mail.", risk: .externalCommit),
      ToolDefinition(name: "imessage_list_recent", serverID: "imessage", description: "Read recent macOS Messages.", risk: .readOnly),
      ToolDefinition(name: "imessage_send", serverID: "imessage", description: "Send an iMessage.", risk: .externalCommit),
      ToolDefinition(name: "local_files_list", serverID: "local-files", description: "List files in a granted folder.", risk: .readOnly),
      ToolDefinition(name: "local_files_read", serverID: "local-files", description: "Read a file in a granted folder.", risk: .readOnly),
      ToolDefinition(name: "local_files_write", serverID: "local-files", description: "Write a file in a granted folder.", risk: .externalCommit),
    ]
    await catalog.registerTools(definitions)

    await dispatcher.registerExternalHandler(for: "calendar_list_events") { _, args in
      let days = Int(args.objectValue?["days"]?.intValue ?? 7)
      return try await calendar.listUpcomingEvents(daysAhead: days)
    }
    await dispatcher.registerExternalHandler(for: "calendar_create_event") { _, args in
      let obj = args.objectValue ?? [:]
      return try await calendar.createEvent(
        title: obj["title"]?.stringValue ?? "Event",
        startISO: obj["start"]?.stringValue ?? "",
        endISO: obj["end"]?.stringValue ?? "",
        notes: obj["notes"]?.stringValue
      )
    }
    await dispatcher.registerExternalHandler(for: "reminders_list") { _, args in
      let includeDone = args.objectValue?["include_completed"]?.boolValue ?? false
      return try await calendar.listReminders(includeCompleted: includeDone)
    }
    await dispatcher.registerExternalHandler(for: "reminders_create") { _, args in
      let obj = args.objectValue ?? [:]
      return try await calendar.createReminder(
        title: obj["title"]?.stringValue ?? "Reminder",
        notes: obj["notes"]?.stringValue
      )
    }
    await dispatcher.registerExternalHandler(for: "mail_list_inbox") { _, args in
      let limit = Int(args.objectValue?["limit"]?.intValue ?? 15)
      return try await mail.listInbox(limit: limit)
    }
    await dispatcher.registerExternalHandler(for: "mail_send") { _, args in
      let obj = args.objectValue ?? [:]
      return try await mail.sendMail(
        to: obj["to"]?.stringValue ?? "",
        subject: obj["subject"]?.stringValue ?? "",
        body: obj["body"]?.stringValue ?? ""
      )
    }
    await dispatcher.registerExternalHandler(for: "imessage_list_recent") { _, args in
      let limit = Int(args.objectValue?["limit"]?.intValue ?? 20)
      return try await messages.listRecentMessages(limit: limit)
    }
    await dispatcher.registerExternalHandler(for: "imessage_send") { _, args in
      let obj = args.objectValue ?? [:]
      return try await messages.sendMessage(
        to: obj["to"]?.stringValue ?? "",
        text: obj["text"]?.stringValue ?? ""
      )
    }
    await dispatcher.registerExternalHandler(for: "local_files_list") { _, args in
      try await localFiles.listDirectory(path: args.objectValue?["path"]?.stringValue ?? "")
    }
    await dispatcher.registerExternalHandler(for: "local_files_read") { _, args in
      try await localFiles.readFile(path: args.objectValue?["path"]?.stringValue ?? "")
    }
    await dispatcher.registerExternalHandler(for: "local_files_write") { _, args in
      let obj = args.objectValue ?? [:]
      return try await localFiles.writeFile(
        path: obj["path"]?.stringValue ?? "",
        content: obj["content"]?.stringValue ?? ""
      )
    }
  }
}
