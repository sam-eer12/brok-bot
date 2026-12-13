import Foundation
import BrokKit

/// Answers Relay's tools (RelayTools) for its own run: BrowserModel.perform sends them here
/// only for a task that holds `allowRelay`. Delegated runs start through AgentModel.dispatch, so
/// each one is an ordinary Brok thread with its own capability, limits and history.
@MainActor final class RelayToolHost {
  unowned let relay: RelayOrchestrator
  init(relay: RelayOrchestrator) { self.relay = relay }
  var agent: AgentModel { relay.agent }
  var browser: BrowserModel { relay.browser }
  /// Personal-tab bindings never persist or come from model arguments.
  var herePages: [String: BrokPage] = [:]

  /// The frame of the turn this call came from (`call`), never another running turn's. Only
  /// `call` and `clicked` enter the host's tools, and each binds one; with none (a path that
  /// skipped both) it is a frame of nobody's turn, which the person's checks refuse.
  var frame: TurnFrame {
    if let frame = relay.frames.frame(for: TurnFrame.calling) { return frame }
    assertionFailure("A tool host read outside call or clicked")
    return Self.nobody
  }
  private static let nobody = TurnFrame(
    thread: "", serial: 0, admission: .unattended, unattended: true, personWords: nil, readOutside: true, profile: "",
    acting: nil)
  /// The assistant the calling turn acts for: nil for a schedule of the person's own.
  var acting: RelayProfile? { frame.acting.map(relay.profile(id:)) }
  /// The refusal for `place` for the assistant this turn acts for (AssistantScope).
  func placeRefusal(_ place: AssistantPlace) -> String? { acting.flatMap { relay.placeRefusal(place, for: $0) } }
  /// Who is asking, for the approval door: the calling turn, at the level as it is at this step.
  func standing(present: Bool? = nil) -> ApprovalDoor.Standing { RelayOrchestrator.standing(frame, level: relay.level, present: present) }

  static let noTurn = "No turn of Brok's runs in this chat, so nothing was done."

  /// `thread`: the chat of the run that called. A call from a chat with no turn of Brok's
  /// running refuses; everything else the call reads is its own turn's frame.
  func call(_ name: String, _ a: [String: Any], thread: String?) async throws -> [String: Any] {
    guard let entry = thread.flatMap({ relay.frames[$0] }) else { throw BrokError.invalid(Self.noTurn) }
    return try await TurnFrame.$calling.withValue(entry) { try await answer(name, a) }
  }
  /// The person's own click outside any turn runs `body` as their frame on the chat on screen.
  func clicked<T>(_ body: () async throws -> T) async rethrows -> T {
    try await TurnFrame.$calling.withValue(relay.clickFrame) { try await body() }
  }

  private func answer(_ name: String, _ a: [String: Any]) async throws -> [String: Any] {
    if RelayTools.personalNames.contains(name) { return try await personalTool(name, a) }
    if RelayTools.researchNames.contains(name) { return try await researchTool(name, a) }
    // A scheduled run acting on the person's words sets its follow-up for itself (RelayFollowUp).
    // Any other turn the person did not start changes schedules as `Admission` says: it applies.
    if name == "reminder_create", !frame.byPerson, frame.unattended, let words = frame.authority {
      return try followUp(a, source: words, profileID: frame.acting)
    }
    // In the person's own turn, a check-back on something Brok did needs no card either: it
    // acts only on what they typed in this turn.
    if name == "reminder_create", a["follow_up"] as? Bool == true, frame.byPerson,
      !frame.typedWords.isEmpty
    {
      return try followUp(a, source: frame.typedWords, profileID: frame.acting)
    }
    if MacFiles.toolNames.contains(name) {
      let gate = MacFiles.call(
        on: MacFiles.readsWholeMac(), personStarted: frame.byPerson,
        // The card is drawn in the chat on screen, so the turn must be that chat's own.
        mayOffer: BrokSetup.mayOffer(personStarted: frame.byPerson, unattended: frame.unattended)
          && frame.thread == relay.threadID,
        declinedHere: relay.dismissedSetupOffersHere.contains(.files))
      // Asked about their files while reading is off: the card goes up at the moment of use. It
      // only shows; the person's click on it is what turns reading on.
      if gate == .offer { relay.offerSetup(.files) }
      let result = try await RelayFileTools.call(name, a, gate: gate)
      // The person's files are personal, like their mail: a chat that saw them keeps out of
      // Brok's computer, so nothing read here can leave through it. Withheld if not saved.
      guard relay.agent.markPersonalRead(thread: frame.thread) else {
        throw BrokError.invalid(BrowserModel.personalMarkWithheld)
      }
      return result
    }
    // Brok's own window (AppPlaceTools.swift): its map, showing a place, reading one, the Board.
    if AppPlaces.toolNames.contains(name) { return try await appTool(name, a) }
    // Runtime capabilities registered in `Library/capabilities/*.json` (`cap:<slug>.<action>`).
    if CapabilitySpec.parseToolName(name) != nil {
      let host = ensureCapabilityHost()
      let turnStanding = standing(present: frame.admission != .unattended)
      return try await host.execute(
        toolName: name,
        arguments: a,
        standing: turnStanding,
        allowShell: { [self] in try requireShellCapabilityAccess() },
        confirm: { [relay, frame] title, detail, shown, effect in
          let human = await relay.confirmAnswer(
            title,
            detail,
            button: "Run",
            decline: "Don't run",
            thread: frame.thread,
            more: shown,
            moreName: "the action",
            moreOpen: true,
            effect: effect
          )
          relay.note(title, human == .yes ? .allowed : .declined)
          return human
        }
      )
    }
    switch name {
    case "setup_offer":
      guard BrokSetup.mayOffer(personStarted: frame.byPerson, unattended: frame.unattended) else {
        throw BrokError.invalid("Setup controls can be offered only while answering the person, never by an automatic turn.")
      }
      let topic = try BrokSetup.topic(a)
      relay.offerSetup(topic)
      return ["offered": topic.rawValue, "settings_changed": false,
              "note": "The card is in the chat and no setting has changed. In one short line, say why it helps with what they asked (for files: what you would look for on their Mac once they allow it). Do not describe the card or how it works."]
    case "agent_start":
      return try await start(a)
    case "agent_status":
      if let run = a["run"] as? String { return try status(of: run, detailed: true) }
      return overview()
    case "sessions_overview", "sessions_list", "session_read": return try await sessionTool(name, a)
    case "agent_send": return try await send(a)
    case "agent_wait": return try await wait(a)
    case "agent_stop": return try stop(a) // Stopping a run Brok started only ends work; it never acts.
    // Shared memory (RelayMemoryShell.swift): `Admission` decides each change; recall reads.
    case "remember": return try await remember(a)
    case "recall": return try await relay.recallFacts(a["query"] as? String, limit: a["limit"] as? Int ?? 10, frame: frame)
    case "chats_search": return try relay.searchChats(a["query"] as? String, limit: a["limit"] as? Int, frame: frame)
    case "forget": return try await forget(a)
    case "rule_save": return try await saveRule(a)
    // A rule is a memory record: removing one is a forget, with the same Undo.
    case "rule_undo": return try await forget(a)
    case "memory_share": return try await shareMemory(a)
    case ChatSettings.tool: return try await changeSetting(a)
    case "assistant_op": return try await runAssistantOp(a)
    case "device_connect_card": return try openDeviceConnectCard(a)
    case "device_add": return try await addDevice(a)
    case "device_switch": return try await switchDevice(a)
    case "device_remove": return try removeDevice(a)
    case "device_provider_register": return try await registerDeviceProvider(a)
    case "device_probe": return try await probeDevice(a)
    case "capability_detect": return detectCapability(a)
    case "capability_register": return try await registerCapability(a)
    case "instructions_propose": return try await proposeInstructions(a)
    // A plain reminder only shows in the user's own UI; a request for later (action) is gated in createReminder.
    case "reminder_create": return try await createReminder(a)
    case "reminder_list":
      // A To do card's deadline is the board's: its words may come from a page or mail.
      let listed: [RelayReminder] = relay.reminders.filter { !TodoBoard.isReminder($0.id) }
      return ["reminders": listed.sorted { $0.due < $1.due }.map(Self.reminder), "now": Self.stamp(Date())]
    case "reminder_update": return try await updateReminder(a)
    case "goal_create": return try await createGoal(a)
    case "goal_update": return try await updateGoal(a)
    case "reminder_cancel": // Removing one of Brok's own reminders only stops later work; it never acts.
      guard let id = a["id"] as? String, let reminder = relay.reminders.first(where: { $0.id == id }) else {
        throw BrokError.invalid("No reminder has that id. Use reminder_list to find it.")
      }
      if TodoBoard.isReminder(id) { throw Self.boardReminder }
      if let refusal = ownerRefusal(reminder.profileID) { throw BrokError.invalid(refusal) }
      // Recorded like the user's own changes, so Settings can undo it.
      relay.changeReminder(id, actor: "relay", "Cancelled \(RelayOrchestrator.short(reminder.text))") { $0 = nil }
      return ["cancelled": id]
    case "notify": // Notify only changes the user's own UI and can't act on a site.
      // A goal check notifies only for new findings, so a page cannot turn each check into a ping.
      guard !frame.checkingGoal else {
        throw BrokError.invalid("A goal check reports new findings with NEW: lines; Brok notifies for them.")
      }
      guard let text = (a["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
        throw BrokError.invalid("text is required")
      }
      // The body holds the assistant's name only (SPEC I14): the words can come from mail, pages
      // or another app, so they stay in the chat, in the reply.
      let name = relay.notificationName(thread: frame.thread)
      TaskNotifications.shared.post(
        threadID: frame.thread, title: name, body: RelayOrchestrator.updateBody(name), always: true)
      return ["notified": true, "note": "The notification says only that \(name) has an update. Say what it is about in your reply."]
    case "skill_list":
      return ["skills": PluginHost.shared.skills.map { ["name": $0.name, "description": $0.description] }]
    case "skill_read":
      guard let name = a["name"] as? String, let skill = PluginHost.shared.skills.first(where: { $0.name == name }) else {
        throw BrokError.invalid("No skill by that name. Use skill_list.")
      }
      // A saved skill is written with no other files; anything added to its folder later is not read.
      let saved = PluginHost.shared.savedSkills.contains { $0.folder == skill.folder }
      if let file = a["file"] as? String, !file.isEmpty {
        if saved { throw BrokError.invalid("A saved skill has no other files.") }
        return ["skill": name, "file": file, "text_untrusted": try SkillParser.supportFile(file, in: skill)]
      }
      var out: [String: Any] = ["skill": name, "instructions": skill.instructions, "files": saved ? [] : SkillParser.files(of: skill)]
      if let compatibility = skill.compatibility { out["compatibility"] = compatibility }
      return out
    case "watch_create": return try await createWatch(a)
    case "ask_user":
      let parsed = try RelayAsk.parse(a)
      // Nobody watches the run: no form waits, and the question goes in the reply's NEEDS INPUT.
      if let unattended = RelayAsk.unattended(frame.unattended) { return unattended }
      relay.note("Asked: \(String(parsed.title.prefix(80)))", .auto)
      if let answers = await relay.ask(parsed.title, parsed.questions) {
        return RelayAsk.result(answers)
      }
      return ["timeout": true]
    case "watch_list":
      return [
        "watches": relay.watches.map(Self.watch), "now": Self.stamp(Date()),
        "max": RelayWatch.maxWatches,
      ]
    case "watch_cancel": // Removing one of Brok's own watches only stops later checks; it never acts.
      guard let id = a["id"] as? String, let watch = relay.watches.first(where: { $0.id == id }) else {
        throw BrokError.invalid("No watch has that id. Use watch_list to find it.")
      }
      if let refusal = ownerRefusal(watch.profileID) { throw BrokError.invalid(refusal) }
      relay.changeWatch(id, actor: "relay", "Cancelled \(RelayOrchestrator.short(watch.name))") { $0 = nil }
      return ["cancelled": id]
    case "current_page":
      if let refusal = placeRefusal(.page) { throw BrokError.invalid(refusal) }
      return try await currentPage(a)
    // Teams and hand-offs are staffed with no card (`Staffing.decide`, RelayTeams.swift).
    case "team_make": return try await makeTeam(a)
    case "assistant_handoff": return try await handOff(a)
    case "channel_say": return try await channelSay(a)
    case "swarm_start": return try await swarmStart(a)
    // One assistant at a time, judged by the admission rule; each change lands as a receipt
    // with Undo (RelayAssistantTools.swift).
    case "assistant_list": return listAssistants()
    case "assistant_make": return try await makeAssistant(a)
    case "assistant_change": return try await changeAssistant(a)
    case "assistant_delete": return try await deleteAssistant(a)
    case "undo": return try await undoChange(a)
    // A read-only question to other assistants, each in a hidden chat (RelayAsks.swift).
    case "assistant_ask": return try await askAssistants(a)
    // Links another app calls to wake one assistant; the secret never reaches the model (RelayLinks.swift).
    case "hook_make": return try await makeLink(a)
    case "hook_list": return listLinks()
    case "hook_remove": return try removeLink(a)
    // The plan card of live work; it changes nothing (RelayAssistantTools.swift).
    case "plan": return try updatePlan(a)
    // The connect pill for an app the request needs; only the person connects (RelayAssistantTools.swift).
    case "connect_app": return try connectApp(a)
    // A key or card typed into its own card, used only by placeholder for its own hosts (RelaySecrets.swift).
    case "secret_ask": return try secretAsk(a)
    case "service_request": return try await serviceRequest(a)
    // A dashboard card on this reply, in the person's own turn (RelayAssistantTools.swift).
    case "dashboard_make": return try makeDashboard(a)
    // A read-only view on this reply, drawn from the model's blocks; it saves nothing (RelayAssistantTools.swift).
    case "ui_show": return try showView(a)
    // A post for X drawn as it will look; Brok never posts it (RelayAssistantTools.swift).
    case "post_draft": return try draftPost(a)
    // A card for To do: always asks (Add / Decline), and adding starts nothing (TodoBook.swift).
    case "todo_propose": return try await proposeTodo(a)
    case "recipe_run": return try await recipeRun(a)
    case "recipe_update": return try await recipeUpdate(a)
    case "harness_capabilities": return try await capabilities(a)
    case "look_get": return lookInfo()
    case "look_set": return try setLook(a) // look_set only changes the user's own UI and can't act on a site.
    case "look_undo": // look_undo only changes the user's own UI and can't act on a site.
      guard relay.undoLook() else { throw BrokError.invalid("There is no earlier look to go back to.") }
      relay.note("Went back to its look “\(relay.look.name)”", .auto)
      return ["wearing": relay.look.name, "states": relay.look.summary]
    case "look_show":
      guard let state = a["state"] as? String, state == "tour" || RelayLook.State(rawValue: state) != nil else {
        throw BrokError.invalid("state is one of " + RelayLook.State.allCases.map(\.rawValue).joined(separator: ", ") + ", or tour")
      }
      let seconds = Double(min(max((a["seconds"] as? Int) ?? (state == "tour" ? 14 : 5), 2), 30))
      let visible = relay.previewLook(state, seconds)
      var out: [String: Any] = ["showing": state, "seconds": seconds, "on_screen": visible]
      if !visible { out["note"] = "Brok is not on screen, so the user did not see it." }
      return out
    default: throw BrokError.invalid("Unknown Brok tool")
    }
  }

  /// What each paired harness has installed, in the user's setup and optionally one project. Reads
  /// only names and short descriptions off disk, on a background task, through HarnessCatalog.
  private func capabilities(_ a: [String: Any]) async throws -> [String: Any] {
    let ready = Provider.allCases.filter { $0.thinksForBrok && agent.available[$0] != nil }
    let providers: [Provider]
    if let name = (a["harness"] as? String)?.trimmingCharacters(in: .whitespaces), !name.isEmpty {
      providers = [try harness(name)]
    } else {
      providers = ready
    }
    var project: Project?
    if let wanted = (a["project"] as? String)?.trimmingCharacters(in: .whitespaces), !wanted.isEmpty {
      if let refusal = placeRefusal(.project) { throw BrokError.invalid(refusal) }
      guard let id = RelayTools.project(wanted, among: browser.shareableProjects.map { ($0.id, $0.name) }),
        let found = browser.shareableProjects.first(where: { $0.id == id })
      else { throw BrokError.invalid("Name a project from agent_status: " + projectNames()) }
      project = found
    }
    let targets = providers.compactMap(\.driver)
    let path = project?.path
    let reports = await Task.detached {
      targets.map { HarnessCatalog.read($0, project: path) }
    }.value
    let harnesses = reports.map { report -> [String: Any] in
      var entry: [String: Any] = [
        "harness": Provider(report.driver).name, "id": report.driver.rawValue,
        "skills": report.skills.map(Self.cap), "commands": report.commands.map(Self.cap),
        "mcp_servers": report.mcpServers.map(Self.cap),
      ]
      if !report.verified {
        entry["verified"] = false
        entry["note"] = "Read from this agent's documentation; not yet checked against a running copy."
      }
      return entry
    }
    var out: [String: Any] = ["harnesses": harnesses]
    if let project { out["project"] = project.name }
    return out
  }
  static func cap(_ c: HarnessCapability) -> [String: Any] {
    var out: [String: Any] = ["name": c.name, "scope": c.scope.rawValue, "enabled": c.enabled]
    if let detail = c.detail, !detail.isEmpty { out[c.enabled ? "description" : "off_because"] = detail }
    return out
  }

  // MARK: the hologram's look

  private func lookInfo() -> [String: Any] {
    let look = relay.look, store = relay.looks
    let why = store.refusal(own: relay.ownTurn, allowedOnOwn: relay.restyleOnItsOwn, now: Date())
    var out: [String: Any] = [
      "look": look.json, "wearing": look.name, "states_now": look.summary,
      "chosen_by": store.current.by.rawValue,
      "states": RelayLook.State.allCases.map { ["state": $0.rawValue, "means": $0.meaning] },
      "formations": RelayLook.formations.map { ["name": $0.name, "shape": $0.shape] },
      "cores": RelayLook.cores.map { ["name": $0.name, "shape": $0.shape] },
      "ring_styles": RelayLook.styles, "presets": RelayLook.presets.map(\.name),
      "how_to_write": RelayLook.guide, "skill": "design-your-look",
      "may_change_now": why == nil, "earlier_looks": store.history.suffix(5).map(\.look.name),
    ]
    if let why { out["why_not"] = why }
    if let reason = store.current.reason { out["reason"] = reason }
    if store.current.at != .distantPast { out["since"] = Self.stamp(store.current.at) }
    return out
  }
  private func setLook(_ a: [String: Any]) throws -> [String: Any] {
    guard a["look"] != nil || a["preset"] != nil else { throw BrokError.invalid("Give look (only what changes) or preset.") }
    var look = relay.look
    if let name = a["preset"] as? String {
      guard let preset = RelayLook.preset(name) else {
        throw BrokError.invalid("No preset is called \(name). Presets: " + RelayLook.presets.map(\.name).joined(separator: ", "))
      }
      look = preset
    }
    if let patch = a["look"] {
      guard let patch = patch as? [String: Any] else { throw BrokError.invalid("look must be an object") }
      look = try look.applying(patch)
    }
    let reason = (a["reason"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160).description
    let own = relay.ownTurn
    try relay.wear(look, by: .relay, reason: reason?.isEmpty == false ? reason : nil)
    relay.note("Changed its look to “\(look.name)”" + (reason.map { $0.isEmpty ? "" : ": " + $0 } ?? ""), .auto)
    return [
      "wearing": look.name, "states": look.summary, "on_its_own": own,
      "undo": "look_undo goes back; the user can also say “undo your look” or use Settings › General › Brok's look.",
    ]
  }
}
