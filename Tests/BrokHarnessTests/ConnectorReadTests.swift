import Foundation
import Testing
@testable import BrokHarness
@testable import BrokKit

@Suite struct ConnectorReadTests {
  @Test func nativeConnectionGrantsRequireOptIn() {
    let settings = GateSettings()
    for connection in NativeConnection.allCases {
      #expect(!connection.isOn(defaults: settings))
      #expect(!connection.scheduledOn(defaults: settings))
      connection.setOn(true, defaults: settings)
      #expect(connection.isOn(defaults: settings))
      #expect(!connection.scheduledOn(defaults: settings))
      connection.setScheduled(true, defaults: settings)
      #expect(connection.scheduledOn(defaults: settings))
    }
  }

  @Test func sendAttemptsShareOneBudget() {
    var budget = Connections.SendBudget()
    func reserve() -> Bool { budget.reserve() }
    func refill() -> Bool { budget.beginRefill() }
    for _ in 0..<Connections.maxSendsPerTask { #expect(reserve()) }
    #expect(!reserve())
    #expect(refill())
    #expect(!refill())
    #expect(!reserve())
    budget.finishRefill(approved: false)
    #expect(!reserve())
    #expect(refill())
    budget.finishRefill(approved: true)
    for _ in 0..<Connections.maxSendsPerTask { #expect(reserve()) }
    #expect(!reserve())
  }

  @Test func unreadableSiteRulesFailClosedWithoutAnAddress() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let file = root.appendingPathComponent(GateSettings.path)
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try Data("invalid JSON".utf8).write(to: file)
    let settings = GateSettings()
    settings.open(root: root)
    #expect(SiteRules.rule(for: nil, defaults: settings) == .never)
    #expect(SiteRules.rule(for: "https://example.com", defaults: settings) == .never)
  }

  @Test func largeBatch() throws {
    let stream = AsyncStream<WireEvent>.makeStream()
    var reply = DirectHTTPReply()
    for i in 0..<30 {
      let call: [String: Any] = ["index": i, "id": "id_\(i)", "function": ["name": ConnectedApps.callTool, "arguments": "{}"]]
      let frame = ["choices": [["delta": ["tool_calls": [call]]]]]
      try reply.consume(JSONSerialization.data(withJSONObject: frame), events: stream.continuation)
    }
    try reply.consume(Data(#"{"choices":[{"delta":{},"finish_reason":"tool_calls"}]}"#.utf8), events: stream.continuation)
    try reply.validate()
    #expect(reply.calls.map(\.id) == (0..<30).map { "id_\($0)" })
  }

  @Test func internshipScope() throws {
    let request = "Check internship updates"
    var scope = ConnectedApps.GmailReadScope()
    #expect(throws: (any Error).self) { try scope.validate("GMAIL_FETCH_EMAILS", arguments: [:], request: request) }
    try scope.validate("GMAIL_FETCH_EMAILS", arguments: ["query": "{intern interview} -category:social -category:promotions"], request: request)
    scope.record(["messages": [["messageId": "match", "threadId": "wrong"]]])
    try scope.validate("GMAIL_GET_MESSAGE", arguments: ["id": "match"], request: request)
    #expect(throws: (any Error).self) { try scope.validate("GMAIL_GET_MESSAGE", arguments: ["id": "wrong"], request: request) }
    #expect(ConnectedApps.progressOnly("Let me fetch the details."))
    #expect(!ConnectedApps.progressOnly("I found two interview invitations."))
  }

  @Test func compactPagesPreserveIDsAndCursors() throws {
    let messages: [[String: Any]] = [
      ["id": "promo", "labelIds": ["CATEGORY_PROMOTIONS"]],
      ["id": "app", "subject": "Interview", "body": "large"],
      ["id": "alert", "subject": "New jobs for you"]
    ]
    let mail = ConnectedApps.readPage(app: "gmail", slug: "GMAIL_FETCH_EMAILS", request: "internships",
      arguments: [:], response: ["successful": true, "data": ["messages": messages, "nextPageToken": "more"]])
    let page = try #require(mail["data"] as? [String: Any])
    let rows = try #require(page["messages"] as? [[String: Any]])
    #expect(page["nextPageToken"] as? String == "more")
    #expect(rows.compactMap { $0["id"] as? String } == ["app", "alert"])
    #expect(rows.last?["group"] as? String == "job alerts")
    let repos = (1...30).map { ["full_name": "user/repo-\($0)", "default_branch": "trunk", "description": String(repeating: "x", count: 3000)] }
    let result = ConnectedApps.readPage(app: "github", slug: "GITHUB_LIST_REPOSITORIES_FOR_THE_AUTHENTICATED_USER",
      request: "Compare commit counts", arguments: ["page": 1, "per_page": 30], response: ["successful": true, "data": repos])
    let inventory = try #require(result["data"] as? [String: Any])
    #expect(inventory["check_next_page"] as? Int == 2)
    let listed = try #require(inventory["repositories"] as? [[String: Any]])
    #expect(listed.count == 30)
    #expect(listed.last?["default_branch"] as? String == "trunk")
    #expect(listed.first?["description"] == nil)
  }
}
