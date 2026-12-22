#if DEBUG
import Foundation
import SQLite3
import BrokKit

/// The desktop Antigravity index gives Brok read-only history. Its CLI is a separate engine.
func checkAntigravitySessions() {
  func check(_ value: Bool, _ message: String) {
    if !value { fatalError("Antigravity sessions: " + message) }
  }
  let fm = FileManager.default
  let home = fm.temporaryDirectory.appendingPathComponent("brok-antigravity-" + UUID().uuidString).path
  defer { try? fm.removeItem(atPath: home) }
  let roots = SessionHistory.Roots(home: home)
  try! fm.createDirectory(atPath: (roots.antigravityDB as NSString).deletingLastPathComponent, withIntermediateDirectories: true)

  // The columns Antigravity 2.37 writes that Brok reads, with its own values.
  var db: OpaquePointer?
  check(sqlite3_open(roots.antigravityDB, &db) == SQLITE_OK, "fixture opens")
  let sql = """
    PRAGMA journal_mode = WAL;
    CREATE TABLE conversation_summaries (conversation_id text, title text NOT NULL DEFAULT "", preview text NOT NULL DEFAULT "",
      step_count integer NOT NULL DEFAULT 0, last_modified_time datetime NOT NULL, workspace_uris text NOT NULL,
      status text NOT NULL DEFAULT "", parent_conversation_id text NOT NULL DEFAULT "", killed numeric NOT NULL DEFAULT false,
      PRIMARY KEY (conversation_id));
    INSERT INTO conversation_summaries VALUES
      ('idle', 'Shader Lighting', '', 12, '2026-11-21 21:47:28.776582+00:00', '["file:///Users/someone/My%20Game"]', 'CASCADE_RUN_STATUS_IDLE', '', 0),
      ('busy', '', 'Fix the map object', 4, '2026-11-22 08:00:00.5+00:00', '[]', 'CASCADE_RUN_STATUS_RUNNING', '', 0),
      ('parent', 'Parent chat', '', 9, '2026-11-22 09:00:00+00:00', '["file:///tmp/p"]', 'CASCADE_RUN_STATUS_IDLE', '', 0),
      ('helper', 'Helper', '', 3, '2026-11-22 09:01:00+00:00', '["file:///tmp/p"]', 'CASCADE_RUN_STATUS_BUSY', 'parent', 0),
      ('empty', 'Nothing yet', '', 0, '2026-11-22 10:00:00+00:00', '[]', 'CASCADE_RUN_STATUS_IDLE', '', 0),
      ('stopped', 'Stopped', '', 5, '2026-11-22 11:00:00+00:00', '[]', 'CASCADE_RUN_STATUS_RUNNING', '', 1),
      ('nameless', '', '', 2, '2026-11-22 12:00:00+00:00', '', 'CASCADE_RUN_STATUS_IDLE', '', 0);
    """
  check(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK, "fixture fills")
  sqlite3_close(db)

  // Past chats.
  check(SessionHistory.source(roots.antigravityDB, roots: roots)?.driver == .antigravity, "the index is a source")
  check(SessionHistory.source(roots.antigravityDB + "-wal", roots: roots)?.source == roots.antigravityDB, "its log counts as the index")
  check(SessionHistory.source((roots.antigravityDB as NSString).deletingLastPathComponent + "/conversations/x.db", roots: roots) == nil,
        "a chat's own steps are not a source")
  check(roots.folders.contains((roots.antigravityDB as NSString).deletingLastPathComponent), "its folder is watched")
  var history = SessionHistory()
  history.refresh(nil, roots: roots, known: [], hidden: [])
  let past = Dictionary(uniqueKeysWithValues: history.sessions.filter { $0.provider == "antigravity" }.map { ($0.id, $0) })
  check(Set(past.keys) == ["idle", "busy", "parent", "nameless"], "top-level chats with steps, not helpers, empty or stopped ones: \(past.keys.sorted())")
  check(past["idle"]?.cwd == "/Users/someone/My Game", "the folder is the first workspace, decoded")
  check(past["idle"]?.title == "Shader Lighting" && past["busy"]?.title == "Fix the map object" && past["nameless"]?.title == "Antigravity chat",
        "Antigravity's title, else the preview, else a name")
  check(past["idle"]?.date == Date(timeIntervalSince1970: 1_795_297_648), "the date is the chat's last change")
  check(past["busy"]?.cwd == "", "a chat with no workspace has no folder")

  // Working chats, from the app's server.
  let server = "/Applications/Antigravity.app/Contents/Resources/bin/language_server"
  let process = HarnessProcess(pid: 4242, parent: 1, executable: server, arguments: [server], startedAt: Date())
  check(HarnessProcessDiscovery.driver(process) == .antigravity, "the app's server is Antigravity")
  check(HarnessProcessDiscovery.driver(HarnessProcess(pid: 1, parent: 1, executable: server, arguments: [server, "agentapi"])) == nil,
        "its agentapi helper is not")
  check(HarnessProcessDiscovery.driver(HarnessProcess(pid: 1, parent: 1, executable: "/opt/other/bin/language_server")) == nil,
        "another app's language server is not")
  let live = Dictionary(uniqueKeysWithValues: ExternalSessionReader.antigravitySessions(process, home: home).map { ($0.id, $0) })
  check(Set(live.keys) == ["antigravity:busy", "antigravity:parent"], "running chats and chats whose helper runs: \(live.keys.sorted())")
  check(live.values.allSatisfy { $0.state == .running && $0.pid == 4242 && $0.driver == .antigravity }, "working, in the server's process")
  check(live["antigravity:parent"]?.cwd == "/tmp/p" && live["antigravity:busy"]?.title == "Fix the map object", "folder and title as in the list")
  var reader = ExternalSessionReader()
  check(Set(reader.snapshot(processes: [process], home: home).map(\.id)) == Set(live.keys), "the scan lists them")

  check(HarnessDriver.allCases.contains(.antigravity) && HarnessDriver.watched.contains(.antigravity),
        "the CLI is offered and desktop sessions are watched")
  check(HarnessDriver(rawValue: "antigravity") == .antigravity, "stored chats map back to it")
  check(!HarnessDriver.antigravity.readOnly && HarnessDriver.antigravity.signInCommand != nil, "the CLI has a sign-in flow")
  check(HarnessCommands.resume(.antigravity, id: "idle", file: nil, folder: "/tmp") == nil, "no terminal command opens its chats")
  check(HarnessSettings().instances.contains { $0.driver == .antigravity }, "Settings has an Antigravity CLI row")
}

extension AssistantCoreChecks {
  static func antigravitySetup(_ check: Check) throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent("brok-agy-fixture-" + UUID().uuidString)
    try files.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? files.removeItem(at: root) }
    let executable = root.appendingPathComponent("agy")
    let script = """
      #!/bin/sh
      if [ "$1" = --version ]; then
        printf '%s\n' '1.5.25'
        exit 0
      fi
      if [ "$1" = models ] && [ "$BROK_AGY_FIXTURE" = account ]; then
        printf '%s\t%s\n' 'gemini-helium-high' 'Gemini Helium (High)' 'gemini-hydrogen-low' 'Gemini Hydrogen (Low)'
        exit 0
      fi
      [ "$1" = acp ] || exit 2
      IFS= read -r line || exit 2
      case "$line" in *'"initialize"'*) ;; *) exit 2 ;; esac
      printf '%s\n' '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1,"authMethods":[{"id":"oauth-personal"},{"id":"gemini-api-key"}]}}'
      IFS= read -r line || exit 2
      case "$line" in *'"session/new"'*) ;; *) exit 2 ;; esac
      if [ "$BROK_AGY_FIXTURE" = ready ]; then
        printf '%s\n' '{"jsonrpc":"2.0","id":2,"result":{"sessionId":"fixture","configOptions":[{"id":"model","currentValue":"gemini-fixture","options":[{"value":"gemini-fixture","name":"Gemini Fixture"}]}]}}'
      else
        printf '%s\n' '{"jsonrpc":"2.0","id":2,"error":{"code":-32000,"message":"Authentication required"}}'
      fi
      if [ "$BROK_AGY_FIXTURE" = key ]; then
        [ "$GEMINI_API_KEY" = fixture-key ] || exit 2
        IFS= read -r line || exit 2
        case "$line" in *fixture-key*) exit 2 ;; esac
        case "$line" in *'"authenticate"'*) ;; *) exit 2 ;; esac
        case "$line" in *'"gemini-api-key"'*) ;; *) exit 2 ;; esac
        printf '%s\n' '{"jsonrpc":"2.0","id":3,"result":{}}'
        IFS= read -r line || exit 2
        case "$line" in *'"session/new"'*) ;; *) exit 2 ;; esac
        printf '%s\n' '{"jsonrpc":"2.0","id":4,"result":{"sessionId":"fixture","configOptions":[{"id":"model","currentValue":"gemini-key-fixture","options":[{"value":"gemini-key-fixture","name":"Gemini Key Fixture"}]}]}}'
      fi
      while IFS= read -r line; do :; done
      """
    try script.write(to: executable, atomically: false, encoding: .utf8)
    try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let signedOut = HarnessProbe.probeSync(.antigravity, executable: executable.path, environment: ["PATH": "/usr/bin:/bin"])
    let signedIn = HarnessProbe.probeSync(
      .antigravity, executable: executable.path, environment: ["PATH": "/usr/bin:/bin", "BROK_AGY_FIXTURE": "ready"])
    let accountOnly = HarnessProbe.probeSync(
      .antigravity, executable: executable.path, environment: ["PATH": "/usr/bin:/bin", "BROK_AGY_FIXTURE": "account"])
    let apiKey = HarnessProbe.probeSync(
      .antigravity, executable: executable.path,
      environment: ["PATH": "/usr/bin:/bin", "BROK_AGY_FIXTURE": "key", "GEMINI_API_KEY": "fixture-key"])
    try check(signedOut.version == "1.5.25" && signedOut.auth.signedIn == false && signedOut.models.isEmpty,
              "The actual probe distinguishes installation from sign-in")
    try check(signedIn.auth.signedIn == true && signedIn.models.map(\.id) == ["gemini-fixture"]
                && signedIn.models.first?.isDefault == true,
              "The actual probe supplies the signed-in account's model IDs and current selection")
    try check(accountOnly.auth.signedIn == true && accountOnly.auth.problem != nil
                && accountOnly.models.map(\.id) == ["gemini-helium-high", "gemini-hydrogen-low"],
              "A signed-in CLI still lists its account models when the guarded session requires separate setup")
    try check(apiKey.auth.signedIn == true && apiKey.auth.problem == nil && apiKey.models.map(\.id) == ["gemini-key-fixture"],
              "The guarded probe uses the advertised key method before retrying model discovery")
    // Optional developer check against an installed copy. It never signs in or sends a prompt.
    if let path = ProcessInfo.processInfo.environment["BROK_VERIFY_AGY"], path.hasPrefix("/") {
      let environment = AgentFileGuard.environment(
        ProcessInfo.processInfo.environment.merging(HarnessDriver.antigravity.quietEnvironment) { _, value in value },
        driver: .antigravity)
      let live = HarnessProbe.probeSync(.antigravity, executable: path, environment: environment)
      try check(live.auth.signedIn != nil,
                "Installed agy reports its sign-in state through the app's guarded ACP probe")
      if live.auth.signedIn == true {
        try check(!live.models.isEmpty,
                  "Installed agy returns \(live.models.count) account models"
                    + (live.auth.problem == nil ? " through guarded ACP" : " through its CLI catalog"))
      }
    }
  }
}
#endif
