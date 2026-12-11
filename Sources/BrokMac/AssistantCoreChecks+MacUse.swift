#if DEBUG
import Foundation
import BrokKit

/// Every assistant reads the person's connected apps and acts only where it is assigned
/// (`AssistantScope.apps`, `RelayTeam.givingConnectedAppsToEveryone`); the person's Mac and
/// Brok's computer only when a message names them with "@" (`MacUse`); and the "@" list's rows.
/// Pure rules only: no network, no window.
extension AssistantCoreChecks {
  static func macUse(_ check: Check) throws {
    try macUseNames(check)
    try macUseTools(check)
    try connectedAppsForAll(check)
    try connectedAppsActing(check)
    try connectedAppsCalls(check)
    try addListConnectors(check)
    try modelModality(check)
  }

  /// The model picker's Multimodal mode: only a model known to take text alone is left out.
  private static func modelModality(_ check: Check) throws {
    let vision = HarnessModel(id: "brok-nvidia/nvidia/nemotron-3.5-super-vl-120b-a12b", name: "VL",
                              facts: ModelFacts(tools: true, vision: true))
    let text = HarnessModel(id: "brok-nvidia/nvidia/nemotron-3-ultra-550b-a55b", name: "Ultra",
                            facts: ModelFacts(tools: true, vision: false))
    let unknown = HarnessModel(id: "claude-sonnet-4-5", name: "Sonnet")
    try check(ModelModality.saved(nil) == .multimodal && ModelModality.saved("nonsense") == .multimodal,
      "Multimodal is the mode until the person picks another")
    try check(ModelModality.saved("all") == .all, "All models is kept once picked")
    try check(ModelModality.multimodal.lists(vision) && !ModelModality.multimodal.lists(text),
      "Multimodal lists a model that takes pictures and leaves out one the catalog says takes text only")
    try check(ModelModality.multimodal.lists(unknown), "A model whose inputs nobody published stays listed")
    try check(BuiltInModel.all.allSatisfy { !ModelModality.multimodal.lists(HarnessModel(id: $0.modelID, name: $0.displayName)) },
      "Brok's own built-in models take text only and are left out")
    try check([vision, text, unknown].allSatisfy(ModelModality.all.lists), "All models lists every one")
  }

  private static func macUseNames(_ check: Check) throws {
    try check(MacUse.named(in: "@Mac open Notes and file the receipt") == [.mac], "@Mac at the start names the person's Mac")
    try check(MacUse.named(in: "check @notes, then add it to @Calendar.") == [.notes, .calendar],
      "Names anywhere in a message count, in any case, before punctuation")
    try check(MacUse.named(in: "(@Computer) build it") == [.computer], "A name in brackets counts")
    try check(MacUse.named(in: "mail sam@mac.com about @Macintosh") == [], "An email address and a longer word name nothing")
    try check(MacUse.named(in: "@Mail2 and @mail_box") == [], "A name followed by digits or an underscore names nothing")
    try check(MacUse.named(in: "summarise my inbox") == [], "A message without @ names nothing")
    try check(MacUse.named(in: "@iMessage her") == [.messages], "A familiar alias names its connector")
    try check(MacUse.allCases.allSatisfy { MacUse.named(in: $0.mention) == [$0] }, "Each connector's own mention names it alone")
    try check(MacUse.mac.covers(.notes) && MacUse.mac.covers(.mail) && !MacUse.mac.covers(.computer),
      "@Mac covers every app on the Mac, never Brok's computer")
    try check(!MacUse.notes.covers(.mac) && MacUse.allows(.calendar, granted: [.mac]) && !MacUse.allows(.mac, granted: [.notes]),
      "A single app's name covers only that app")
  }

  private static func macUseTools(_ check: Check) throws {
    try check(["mac_observe", "mac_act", "mac_script", LocalExecution.toolName].allSatisfy { MacUse.of(tool: $0) == .mac },
      "Every tool that acts on the person's Mac is a Mac use")
    try check(ComputerTools.names.allSatisfy { MacUse.of(tool: $0) == .computer }, "Every computer_* tool is Brok's computer")
    let native: [(NativeConnection, MacUse)] = [(.calendar, .calendar), (.reminders, .reminders), (.contacts, .contacts), (.notes, .notes)]
    try check(native.allSatisfy { connection, use in connection.toolNames.allSatisfy { MacUse.of(tool: $0) == use } },
      "Calendar, Reminders, Contacts and Notes tools belong to their own connector")
    try check(MacUse.of(tool: "mail_send") == .mail && MacUse.of(tool: "messages_read") == .messages, "Mail and Messages tools belong to their app")
    try check(["open", "read", ConnectedApps.callTool, ConnectedApps.listTool, "assistant_handoff"].allSatisfy { MacUse.of(tool: $0) == nil },
      "Web, connected-app and team tools are never asked as a Mac use")
    let none = MacUse.promptLine(granted: [])
    let some = MacUse.promptLine(granted: [.notes])
    try check(none.contains("asks the user on a card") && some.contains("@Notes") && some.contains("connected apps"),
      "The turn's line says what the message named and that connected apps come first")
  }

  private static func connectedAppsForAll(_ check: Check) throws {
    typealias S = AssistantScope
    let gmail = S.composioAppKey("gmail")
    let team = RelayTeam(profiles: [
      RelayProfile(id: "main", name: "Babbage"),
      RelayProfile(id: "w", name: "worker", scope: S(destinations: [.web, .mac, .mail])),
      RelayProfile(id: "m", name: "Mailer", scope: S(destinations: [.connectedApps], apps: [gmail])),
      RelayProfile(id: "e", name: "Every", scope: S(destinations: [.connectedApps])),
    ], activeID: "main", mainRenamed: true)
    let given = team.givingConnectedAppsToEveryone()
    try check(given.connectedAppsForAll == true, "Giving connected apps to everyone is marked, so it runs once")
    try check(given.profiles[0].scope == nil, "The main assistant keeps the person's own settings")
    try check(given.profiles[1].scope?.destinations == [.web, .mac, .mail, .connectedApps] && given.profiles[1].scope?.apps == [],
      "An assistant without connected apps reads them now and acts in none")
    try check(given.profiles[2].scope?.apps == [gmail] && given.profiles[3].scope?.apps == nil,
      "An assistant that had connected apps keeps its list, now the apps it acts in")
    var later = given
    later.profiles[1].scope?.destinations.remove(.connectedApps)
    try check(later.givingConnectedAppsToEveryone() == later, "Once marked, an assistant the person turns them off for stays off")
    let launched = RelayTeam.launching(team)
    try check(launched.rewrite && launched.team.profiles[1].scope?.destinations.contains(.connectedApps) == true,
      "Launch gives every assistant connected apps once and saves the team")
    try check(!RelayTeam.launching(launched.team).rewrite, "The next launch changes nothing")
    try check(RelayTeam.launching(nil).team.connectedAppsForAll == true, "A fresh library starts marked")
    let added = RelayTeam.fresh().adding("Scout")?.profiles.last?.scope
    try check(added?.destinations.contains(.connectedApps) == true && added?.apps == [],
      "A new assistant reads connected apps and acts in none until assigned")
  }

  private static func connectedAppsActing(_ check: Check) throws {
    typealias S = AssistantScope
    let gmail = S.composioAppKey("gmail")
    let slack = S.composioAppKey("slack")
    try check(S(destinations: [.connectedApps]).actsIn(gmail), "No list acts in every app")
    try check(!S(destinations: [.connectedApps], apps: []).actsIn(gmail), "An empty list acts in no app")
    try check(S(destinations: [.connectedApps], apps: [gmail]).actsIn(gmail) && !S(destinations: [.connectedApps], apps: [gmail]).actsIn(slack),
      "A list acts only in its apps")
    let back = S.actRefusal(name: "worker", app: "Gmail", reportTo: "Babbage")
    try check(back.contains("isn't assigned to act in Gmail") && back.contains("Babbage handed you this work and makes that change"),
      "A hand-off's target hears to report the change back to the assistant that handed it the work")
    let alone = S.actRefusal(name: "worker", app: "Gmail", reportTo: nil)
    try check(alone.contains("assistant_handoff") && alone.contains("nothing was sent"),
      "An assistant on its own hears to hand the change to one assigned to the app")
    // A seat never acts wider than the assistant that handed it the work.
    let maker = Reach.ofPerson(S(destinations: [.web, .connectedApps]))
    let seat = maker.narrowed(to: S(destinations: [.connectedApps], apps: [gmail])).narrowed(to: S(destinations: [.connectedApps], apps: [slack]))
    try check(seat.scope.allows(.connectedApps) && !seat.scope.actsIn(gmail) && !seat.scope.actsIn(slack),
      "A hand-off acts only in apps both it and the assistant that handed it the work may act in")
  }

  private static func connectedAppsCalls(_ check: Check) throws {
    let helper = Set(ToolSchema.everyTool(["--connected-apps", "--team"]).compactMap { $0["name"] as? String })
    try check(helper.contains(ConnectedApps.callTool) && helper.contains(ConnectedApps.listTool),
      "A hand-off's helper offers connected apps without Brok's own tools")
    try check(!Set(ToolSchema.everyTool(["--team"]).compactMap { $0["name"] as? String }).contains(ConnectedApps.callTool),
      "Without the flag no run is offered connected apps")
    let call = ToolSchema.connectedAppTools.first { $0["name"] as? String == ConnectedApps.callTool }
    let required = ((call?["inputSchema"] as? [String: Any])?["required"] as? [String]) ?? []
    try check(required == ["tool"], "A call needs only the tool's slug: the app is read from it when left out")
    try check(ConnectedApps.app(ofTool: "GMAIL_SEND_EMAIL", among: ["gmail", "googledrive"]) == "gmail", "A tool's slug names its app")
    try check(ConnectedApps.app(ofTool: "GOOGLEDRIVE_FIND_FILE", among: ["google", "googledrive"]) == "googledrive",
      "The longest app prefix wins")
    try check(ConnectedApps.app(ofTool: "SLACK_SEND_MESSAGE", among: ["gmail"]) == nil, "A tool of an app not listed names none")
    try check(ConnectedApps.app(ofTool: "GMAILX_LIST", among: ["gmail"]) == nil, "A prefix must end at the slug's underscore")
    let account: [String: Any] = ["id": "ca_1", "toolkit": ["slug": "gmail"], "status": "ACTIVE"]
    if let parsed = ConnectedApps.Account(account) {
      let listing = ConnectedApps.accountListing([parsed], actsIn: { _ in false })
      let rows = String(describing: listing["apps_untrusted"] ?? "")
      try check(rows.contains("you_may_act") && (listing["note"] as? String)?.contains("report exactly what should be done") == true,
        "The account listing says where the assistant may act and what to do elsewhere")
    }
    try check(PageTools.exactArguments("{\"to\":\"a@b.c\"}") != nil, "Arguments given as JSON text are read as the object")
  }

  private static func addListConnectors(_ check: Check) throws {
    let rows = [
      AddListRow(kind: .assistant("w"), title: "worker", detail: "Does the work"),
      AddListRow(kind: .app("gmail", connected: true), title: "Gmail", detail: "connected"),
      AddListRow(kind: .connection("app.signalhire", ready: false), title: "SignalHire", detail: "off"),
      AddListRow(kind: .connector(.mac), title: MacUse.mac.label, detail: MacUse.mac.detail),
      AddListRow(kind: .connector(.computer), title: MacUse.computer.label, detail: MacUse.computer.detail),
      AddListRow(kind: .plugin("visualize"), title: "Visualize", detail: ""),
    ]
    try check(rows.map(\.kindLabel) == ["Bot", "Plugin", "Plugin", "Mac", "Computer", "Plugin"],
      "Each row says what it is at its end: Bot, Plugin, Mac or Computer")
    let groups = AddListRules.groups(rows, query: "")
    try check(groups.map(\.section) == [.assistants, .apps, .connectors, .plugins], "Mac & computer sit between Apps and Plugins")
    try check(AddListSection.connectors.heading == "Mac & computer", "Their heading names both")
    try check(AddListRules.adding(MacUse.notes.mention, to: "@no") == "@Notes ", "Picking a connector puts its @name in the message")
    try check(AddListRules.adding(MacUse.mac.mention, to: "open my receipts") == "open my receipts @Mac ", "It goes after the words already there")
    try check(AddListRules.atQuery(AddListRules.adding(MacUse.mac.mention, to: "@ma")) == nil, "A picked @name does not open the list again")
  }
}
#endif
