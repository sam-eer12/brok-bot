import Foundation
import Testing
@testable import BrokKit

/// Every assistant reads the person's connected apps and acts only where it is assigned; the
/// person's Mac and Brok's computer only when a message names them with "@"; the "@" list's rows;
/// the model picker's Multimodal mode; and the hologram's looks.
@Suite("Connected apps for every assistant, Mac use by @, and the model picker's mode")
struct AssistantAppsAndMacUseTests {
  typealias S = AssistantScope
  static let gmail = S.composioAppKey("gmail")
  static let slack = S.composioAppKey("slack")

  // MARK: connected apps for every assistant

  @Test("Launch gives every assistant connected apps once, acting in none it was not given")
  func everyoneReads() {
    let team = RelayTeam(profiles: [
      RelayProfile(id: RelayTeam.mainID, name: RelayTeam.mainName),
      RelayProfile(id: "w", name: "worker", scope: S(destinations: [.web, .mac, .mail])),
      RelayProfile(id: "m", name: "Mailer", scope: S(destinations: [.connectedApps], apps: [Self.gmail])),
    ], activeID: RelayTeam.mainID, mainRenamed: true)
    let launched = RelayTeam.launching(team)
    #expect(launched.rewrite)
    #expect(launched.team.connectedAppsForAll == true)
    #expect(launched.team.profiles[0].scope == nil)
    #expect(launched.team.profiles[1].scope?.destinations == [.web, .mac, .mail, .connectedApps])
    #expect(launched.team.profiles[1].scope?.apps == [])
    #expect(launched.team.profiles[2].scope?.apps == [Self.gmail])
    #expect(!RelayTeam.launching(launched.team).rewrite)
    #expect(RelayTeam.launching(nil).team.connectedAppsForAll == true)
  }

  @Test("Once marked, an assistant the person turns connected apps off for stays off")
  func runsOnce() {
    var team = RelayTeam(profiles: [RelayProfile(id: "w", name: "worker", scope: S(destinations: [.web]))], activeID: "w")
      .givingConnectedAppsToEveryone()
    team.profiles[0].scope?.destinations.remove(.connectedApps)
    #expect(team.givingConnectedAppsToEveryone() == team)
  }

  @Test("A team file written before the mark decodes, and the mark survives saving")
  func markDecodes() throws {
    let old = #"{"activeID":"main","profiles":[{"id":"main","name":"Babbage","createdAt":0}]}"#
    let decoded = try JSONDecoder().decode(RelayTeam.self, from: Data(old.utf8))
    #expect(decoded.connectedAppsForAll == nil)
    let saved = try JSONEncoder().encode(decoded.givingConnectedAppsToEveryone())
    #expect(try JSONDecoder().decode(RelayTeam.self, from: saved).connectedAppsForAll == true)
  }

  @Test("New assistants read connected apps and act in none, however they are made")
  func newAssistants() throws {
    let added = try #require(RelayTeam.fresh().adding("Scout")?.profiles.last?.scope)
    #expect(added.destinations.contains(.connectedApps) && added.apps == [])
    let person: Set<AssistantPlace> = [.web, .mail, .connectedApps]
    let team = RelayTeam.fresh()
    guard case .success(let draft) = AssistantDraft.parse(["name": "Inbox", "can_use": ["web"]], person: person, team: team) else {
      Issue.record("The draft reads")
      return
    }
    #expect(draft.places == [.web, .connectedApps])
    guard case .success(let plan) = team.making(draft, person: person) else {
      Issue.record("The assistant can be made")
      return
    }
    #expect(plan.profile.scope?.destinations == [.web, .connectedApps])
    #expect(plan.profile.scope?.apps == [])
    guard case .success(let none) = AssistantDraft.parse(["name": "Plain", "can_use": ["web"]], person: [.web], team: team) else {
      Issue.record("A draft reads without connected apps")
      return
    }
    #expect(none.places == [.web])
  }

  @Test("An assistant acts only in the apps it is assigned; a hand-off never wider than its sender")
  func acting() {
    #expect(S(destinations: [.connectedApps]).actsIn(Self.gmail))
    #expect(!S(destinations: [.connectedApps], apps: []).actsIn(Self.gmail))
    let mailer = S(destinations: [.connectedApps], apps: [Self.gmail])
    #expect(mailer.actsIn(Self.gmail) && !mailer.actsIn(Self.slack))
    let seat = Reach.ofPerson(S(destinations: [.connectedApps])).narrowed(to: mailer).narrowed(to: S(destinations: [.connectedApps], apps: [Self.slack]))
    #expect(seat.scope.allows(.connectedApps))
    #expect(!seat.scope.actsIn(Self.gmail) && !seat.scope.actsIn(Self.slack))
  }

  @Test("A change outside an assistant's apps says to report it back, naming who makes it")
  func reportBack() {
    let back = S.actRefusal(name: "worker", app: "Gmail", reportTo: "Babbage")
    #expect(back.contains("isn't assigned to act in Gmail"))
    #expect(back.contains("Babbage handed you this work and makes that change"))
    let alone = S.actRefusal(name: "worker", app: "Gmail", reportTo: nil)
    #expect(alone.contains("assistant_handoff") && alone.contains("nothing was sent"))
  }

  // MARK: connected-app tools

  @Test("A hand-off's helper offers connected apps; no run without the flag")
  func helperTools() throws {
    let offered = Set(ToolSchema.everyTool(["--connected-apps", "--team"]).compactMap { $0["name"] as? String })
    #expect(offered.isSuperset(of: ConnectedApps.toolNames))
    #expect(Set(ToolSchema.everyTool(["--team"]).compactMap { $0["name"] as? String }).isDisjoint(with: ConnectedApps.toolNames))
    let call = try #require(ToolSchema.connectedAppTools.first { $0["name"] as? String == ConnectedApps.callTool })
    #expect((call["inputSchema"] as? [String: Any])?["required"] as? [String] == ["tool"])
  }

  @Test("A tool's slug names its app, the longest prefix winning at an underscore")
  func appOfTool() {
    #expect(ConnectedApps.app(ofTool: "GMAIL_SEND_EMAIL", among: ["gmail", "googledrive"]) == "gmail")
    #expect(ConnectedApps.app(ofTool: "GOOGLEDRIVE_FIND_FILE", among: ["google", "googledrive"]) == "googledrive")
    #expect(ConnectedApps.app(ofTool: "SLACK_SEND_MESSAGE", among: ["gmail"]) == nil)
    #expect(ConnectedApps.app(ofTool: "GMAILX_LIST", among: ["gmail"]) == nil)
  }

  @Test("The account listing says where the assistant may act, only when asked")
  func listing() throws {
    let account = try #require(ConnectedApps.Account(["id": "ca_1", "toolkit": ["slug": "gmail"], "status": "ACTIVE"]))
    let acting = ConnectedApps.accountListing([account], actsIn: { _ in false })
    #expect(String(describing: acting["apps_untrusted"] ?? "").contains("you_may_act"))
    #expect((acting["note"] as? String)?.contains("report exactly what should be done") == true)
    let plain = ConnectedApps.accountListing([account])
    #expect(!String(describing: plain["apps_untrusted"] ?? "").contains("you_may_act"))
  }

  // MARK: Mac use by @

  @Test("@ names a Mac app or Brok's computer as a whole word, in any case")
  func naming() {
    #expect(MacUse.named(in: "@Mac open Notes") == [.mac])
    #expect(MacUse.named(in: "check @notes, then add it to @Calendar.") == [.notes, .calendar])
    #expect(MacUse.named(in: "(@Computer) build it") == [.computer])
    #expect(MacUse.named(in: "mail sam@mac.com about @Macintosh") == [])
    #expect(MacUse.named(in: "@Mail2 and @mail_box") == [])
    #expect(MacUse.named(in: "@iMessage her") == [.messages])
    #expect(MacUse.allCases.allSatisfy { MacUse.named(in: $0.mention) == [$0] })
  }

  @Test("@Mac covers every app on the Mac, never Brok's computer; one app covers itself")
  func covering() {
    #expect(MacUse.allows(.notes, granted: [.mac]) && MacUse.allows(.mail, granted: [.mac]))
    #expect(!MacUse.allows(.computer, granted: [.mac]))
    #expect(!MacUse.allows(.mac, granted: [.notes]) && !MacUse.allows(.calendar, granted: [.notes]))
  }

  @Test("Every Mac, connection and computer tool is a Mac use; web and app tools are not")
  func tools() {
    #expect(MacUse.macTools.allSatisfy { MacUse.of(tool: $0) == .mac })
    #expect(ComputerTools.names.allSatisfy { MacUse.of(tool: $0) == .computer })
    #expect(NativeConnection.calendar.toolNames.allSatisfy { MacUse.of(tool: $0) == .calendar })
    #expect(NativeConnection.notes.toolNames.allSatisfy { MacUse.of(tool: $0) == .notes })
    #expect(MacUse.of(tool: "mail_send") == .mail && MacUse.of(tool: "messages_read") == .messages)
    #expect(["open", "read", ConnectedApps.callTool, ConnectedApps.listTool, "assistant_handoff"].allSatisfy { MacUse.of(tool: $0) == nil })
  }

  @Test("The turn's line says what the message named and puts connected apps first")
  func promptLine() {
    #expect(MacUse.promptLine(granted: []).contains("asks the user on a card"))
    let named = MacUse.promptLine(granted: [.notes])
    #expect(named.contains("@Notes") && named.contains("connected apps"))
  }

  // MARK: the "@" list

  @Test("Each row says what it is, and Mac & computer sit between Apps and Plugins")
  func addList() {
    let rows = [
      AddListRow(kind: .assistant("w"), title: "worker", detail: ""),
      AddListRow(kind: .app("gmail", connected: true), title: "Gmail", detail: "connected"),
      AddListRow(kind: .connection("app.signalhire", ready: false), title: "SignalHire", detail: "off"),
      AddListRow(kind: .connector(.mac), title: MacUse.mac.label, detail: MacUse.mac.detail),
      AddListRow(kind: .connector(.computer), title: MacUse.computer.label, detail: MacUse.computer.detail),
      AddListRow(kind: .plugin("visualize"), title: "Visualize", detail: ""),
    ]
    #expect(rows.map(\.kindLabel) == ["Bot", "Plugin", "Plugin", "Mac", "Computer", "Plugin"])
    #expect(AddListRules.groups(rows, query: "").map(\.section) == [.assistants, .apps, .connectors, .plugins])
    #expect(Set(rows.map(\.id)).count == rows.count)
  }

  @Test("Picking a connector puts its @name in the message without reopening the list")
  func pickingConnector() {
    #expect(AddListRules.adding(MacUse.notes.mention, to: "@no") == "@Notes ")
    #expect(AddListRules.adding(MacUse.mac.mention, to: "open my receipts") == "open my receipts @Mac ")
    #expect(AddListRules.atQuery(AddListRules.adding(MacUse.mac.mention, to: "@ma")) == nil)
  }

  // MARK: the model picker's mode

  @Test func attachmentDoesNotImplyVision() throws {
    let raw = #"{"p":{"name":"P","models":{"audio":{"tool_call":true,"attachment":true,"modalities":{"input":["text","audio"]}},"image":{"tool_call":true,"modalities":{"input":["text","image"]}}}}}"#
    let catalog = try #require(ModelCatalog.decode(Data(raw.utf8), source: "fixture"))
    #expect(catalog.providers["p"]?.models["audio"]?.facts.vision == false)
    #expect(catalog.providers["p"]?.models["image"]?.facts.vision == true)
  }

  @Test("Multimodal is the default and requires verified image input")
  func modality() {
    let vision = HarnessModel(id: "brok-nvidia/nvidia/nemotron-3.5-super-vl-120b-a12b", name: "VL", facts: ModelFacts(vision: true))
    let text = HarnessModel(id: "brok-nvidia/nvidia/nemotron-3-ultra-550b-a55b", name: "Ultra", facts: ModelFacts(vision: false))
    let unknown = HarnessModel(id: "claude-sonnet-4-5", name: "Sonnet")
    #expect(ModelModality.saved(nil) == .multimodal && ModelModality.saved("nonsense") == .multimodal)
    #expect(ModelModality.saved("all") == .all)
    #expect(ModelModality.multimodal.lists(vision) && !ModelModality.multimodal.lists(text))
    #expect(!ModelModality.multimodal.lists(unknown))
    #expect(BuiltInModel.all.allSatisfy { !ModelModality.multimodal.lists(HarnessModel(id: $0.modelID, name: $0.displayName)) })
    #expect([vision, text, unknown].allSatisfy(ModelModality.all.lists))
  }

  // MARK: looks

  @Test("The looks are Brok, Ember, Mono and Sakura; Reactor and Aurora are gone")
  func looks() {
    #expect(RelayLook.presets.map(\.name) == ["Brok", "Ember", "Mono", "Sakura"])
    #expect(RelayLook.brok.name == "Brok")
    #expect(RelayLook.preset("Reactor") == nil && RelayLook.preset("aurora") == nil)
    #expect(RelayLook.presets.allSatisfy { $0.problems().isEmpty })
  }
}
