import Network
import os
import BrokKit
import BrokHarness
import SwiftUI
import WebKit

/// A task's browser tool calls: the per-task tool line (ToolGate), `handle` and `perform`, and the
/// end of a task's turn.
extension BrowserModel {
  /// A socket call's place in its task's line (ToolGate). Only a call with the task's capability
  /// waits in line; any other goes straight to `handle`, which refuses it as before.
  func enterToolTurn(_ request: [String: Any]) async -> ToolEntry {
    guard let task = request["task"] as? String, let held = tasks[task], let presented = request["token"] as? String,
      AgentAccess.tokensEqual(presented, held.capability.token), !held.finished
    else { return .unchecked }
    let turn = ToolTurns.turn(name: request["name"] as? String ?? "", arguments: request["arguments"])
    let gate = toolGates[task] ?? ToolGate()
    toolGates[task] = gate
    guard let id = await gate.enter(write: turn.write, tab: turn.tab) else {
      if gate.isIdle, toolGates[task] === gate { toolGates[task] = nil }
      return .timedOut
    }
    return .turn(ToolTurn(task: task, gate: gate, id: id))
  }
  func leaveToolTurn(_ turn: ToolTurn) {
    turn.gate.leave(turn.id)
    if turn.gate.isIdle, toolGates[turn.task] === turn.gate { toolGates[turn.task] = nil }
  }
  func handle(_ request: [String: Any], admitted: ApprovalGate.ActionIntent? = nil) async throws -> [String: Any] {
    guard let id = request["task"] as? String, let task = tasks[id],
      let presented = request["token"] as? String, AgentAccess.tokensEqual(presented, task.capability.token),
      !task.finished
    else { throw BrokError.invalid("Invalid or expired browser capability") }
    let raw = request["name"] as? String ?? ""
    // A repl program's own steps are marked, so a bench tells model calls from steps.
    toolAudit.append(request["repl"] as? Bool == true ? "repl:" + raw : raw)
    if toolAudit.count > 1000 { toolAudit.removeFirst() }
    let context = behaviorContexts[id]
    // Resolved before the call: a Stop while it runs clears the run, and the page still
    // belongs to the chat.
    let owner = agentTabs.runs[id]?.threadID ?? id
    let operation = UUID()
    // The journal first: a changing step an earlier send of this request finished is not run
    // again, and the model reads what it returned then.
    let journal = stepJournal.step(thread: owner, tool: raw, arguments: request["arguments"] as? [String: Any] ?? [:])
    if case .replay(let entry) = journal.before, case .done(let result) = entry.outcome {
      relayTask(id, tasks[id])?.note("Already done for this request, not run again: \(raw)", .auto)
      noteOutsideContent(task: id, tool: raw)
      let then = PageFence.fence(UntrustedText.escape(UntrustedText.capped(AgentPrivacy.redact(result))))
      // A program reads a step's result as a page, which a note is not: it stops here, and the
      // model reads why.
      if request["repl"] as? Bool == true { throw BrokError.invalid(StepJournal.replayedInProgram + "\n" + then) }
      return ["note": StepJournal.replayed, "returned_then": then]
    }
    if let context, !recordBehavior(context, .toolRequested, operationID: operation, tool: .browser(raw)) {
      throw BrokError.invalid("The tool was not run because agent history could not be saved.")
    }
    // A warm task can be reused. Bind the result to the run and step before the first suspension.
    let run = agentTabs.hub?.active.first { $0.taskID == id }
    let step = agentTabs.step(task: id, tool: raw, arguments: request["arguments"] as? [String: Any] ?? [:])
    // Only an authenticated call can mark its own step as failed.
    do {
      let result = try await StepJournal.$live.withValue(journal.live) {
        do {
          return try await perform(request, id: id, task: task, operationID: operation, admitted: admitted)
        } catch let check as VerificationCheck {
          return botCheck(check, tab: (request["arguments"] as? [String: Any])?["tab"] as? String ?? "", task: id)
        }
      }
      if let context { recordBehavior(context, .toolReturned, operationID: operation, tool: .browser(raw)) }
      noteOutsideContent(task: id, tool: raw)
      // A repl call's own result carries a shortened page (element lines, not rows): only real
      // tool calls name the latest tab and page.
      let arguments = request["arguments"] as? [String: Any] ?? [:]
      if raw != "repl", let tab = arguments["tab"] as? String ?? result["tab"] as? String { tasks[id]?.lastTab = tab }
      let page = result["page"] as? [String: Any] ?? result
      if raw != "repl", let tab = page["tab"] as? String, page["elements"] != nil {
        tasks[id]?.pages[tab] = AgentPrivacy.sanitize(page) as? [String: Any]
      }
      #if DEBUG
      await BenchTrace.record(raw, request["arguments"] as? [String: Any] ?? [:], result, nil, tabs: tasks[id]?.tabs ?? [])
      #endif
      var shown = AgentPrivacy.sanitize(result, preservingImageData: true) as? [String: Any] ?? [:]
      // A collected table's values are checked against the page text the agent was shown; the
      // page's own address stays in memory only, to open it on the person's click.
      CollectedPages.note(shown, owner: owner, real: page["url"] as? String)
      // Only a result that carries the page's words counts as read; the host leaves, never the text.
      if let host = ReplySources.readHost(page) { onTaskRead?(id, host) }
      // Mail and Messages carry no address: the app names what was read.
      if raw == "mail_read" { onTaskRead?(id, "Mail") } else if raw == "messages_read" { onTaskRead?(id, "Messages") }
      // A download refused, stopped or deleted since the last call (TaskShelf), redacted and fenced.
      // A repl program's own steps go to the program, not the model, so they leave them waiting.
      if request["repl"] as? Bool != true {
        let notices = TaskShelf.shared.takeNotices(task: id)
        if !notices.isEmpty { shown["download_notices"] = PageFence.fence(UntrustedText.escape(UntrustedText.capped(AgentPrivacy.redact(notices.joined(separator: "\n"))))) }
      }
      if journal.live.started != nil { stepJournal.finish(journal.live, thread: owner, result: Self.journalText(shown)) }
      run?.recordToolResult(step, shown: shown)
      return shown
    } catch {
      stepJournal.finish(journal.live, thread: owner, result: nil)
      #if DEBUG
      await BenchTrace.record(raw, request["arguments"] as? [String: Any] ?? [:], [:], error, tabs: tasks[id]?.tabs ?? [])
      #endif
      if let context { recordBehavior(context, .toolFailed, operationID: operation, tool: .browser(raw)) }
      // An error can quote the page or the app, so it counts as outside content too.
      noteOutsideContent(task: id, tool: raw)
      let reason = AgentPrivacy.redact(error.localizedDescription)
      // A connection the person has not turned on: Brok's chat shows a card to turn it on under
      // the reply (ConnectNeed). The model reads the same refusal as before.
      if let relay = relayTask(id, tasks[id]), let thread = threadID(forTask: id),
        let need = ConnectNeed.of(
          tool: raw, arguments: request["arguments"] as? [String: Any] ?? [:], refusal: error.localizedDescription)
      {
        // A hand-off works in a chat the person does not see: its card goes where they asked.
        relay.noteNeed(need, thread: isHandoffTask(id) ? relay.requestChat(forTask: id, browser: self) ?? thread : thread)
      }
      // An unattended run stopped by a site rule is recorded as blocked, not as a failure.
      if let refusal = error as? SiteRuleRefusal, refusal.assistant == nil, let relay = relayTask(id, tasks[id]), relay.runsUnattended {
        relay.scheduledRuleBlock = refusal.site
      }
      agentTabs.stepFailed(task: id, tool: raw, reason, ruleSite: (error as? SiteRuleRefusal).flatMap { $0.assistant == nil ? $0.site : nil })
      onTaskStepFailed?(id, reason)
      throw BrokError.invalid(reason)
    }
  }
  /// A step's result as the journal keeps it: its words, never a picture. A long field is cut
  /// short, not left out.
  nonisolated static func journalText(_ shown: [String: Any]) -> String {
    if let text = shown["text"] as? String { return text }
    let picture = shown["type"] as? String == "image"
    let plain = shown.filter { !($0.value is Data) && !(picture && $0.key == "data") }
      .mapValues { ($0 as? String).map(StepJournal.clip) ?? $0 }
    guard JSONSerialization.isValidJSONObject(plain),
      let data = try? JSONSerialization.data(withJSONObject: plain, options: [.sortedKeys])
    else { return "" }
    return String(decoding: data, as: UTF8.self)
  }
  private func perform(
    _ request: [String: Any], id: String, task: BrowserTask, operationID: UUID,
    admitted: ApprovalGate.ActionIntent? = nil
  ) async throws -> [String: Any] {
    var task = task
    let raw = request["name"] as? String ?? ""
    // What Brok's own turn uses, so a note it keeps knows whether the turn read outside text.
    if task.allowRelay { RelayOrchestrator.shared?.noteTurnTool(raw, thread: threadID(forTask: id)) }
    // Built-in background browser tabs are available directly to Brok's assistant for silent web work.
    // An assistant may be kept off Mac apps (AssistantScope); only narrows what the task holds.
    if ["mac_script", "mac_observe", "mac_act", LocalExecution.toolName].contains(raw), let refusal = assistantRefusal(.mac, taskID: id) {
      throw BrokError.invalid(refusal)
    }
    // An assistant's work uses the person's Mac only when their message named it, else asks first.
    if MacUse.macTools.contains(raw), task.allowMac { try await macUseGate(.mac, taskID: id) }
    if raw == LocalExecution.toolName {
      guard task.allowMac else { throw BrokError.invalid("Mac automation unavailable") }
      return try await macRun(request["arguments"] as? [String: Any] ?? [:], id: id, task: task)
    }
    if raw == "mac_script" {
      guard task.allowMac,
        let source = (request["arguments"] as? [String: Any])?["source"] as? String
      else { throw BrokError.invalid("Mac automation unavailable") }
      let result = try await macScript(source, taskID: id, operationID: operationID)
      // Mac apps hold the person's data: whatever a script returns marks the chat.
      guard notePersonalRead(task: id) else {
        StepJournal.live?.ran()
        throw BrokError.invalid(Self.personalMarkWithheld + " The script did run; do not run it again.")
      }
      return result
    }
    if raw == "mac_observe" || raw == "mac_act" {
      guard task.allowMac else { throw BrokError.invalid("Mac automation unavailable") }
      // Accessibility off: the chat shows its card and the model hears Brok waits (MacAccessWait).
      if let waiting = relayTask(id, task)?.macAccessCall(raw, taskID: id) { return ["result": waiting] }
      let arguments = request["arguments"] as? [String: Any] ?? [:]
      let context = behaviorContexts[id]
      let relay = relayTask(id, task)
      let owner = threadID(forTask: id)
      // The step Relay's policy judged, for its "What I did" list.
      var judged: RelayAutonomy.MacStep?
      // Background work (MacBackground): default to background whenever the setting is enabled and
      // the turn is interactive in a chat (unless the caller explicitly requests `background: false`
      // or passes raw screen coordinates x/y).
      let explicitBackground = arguments["background"] as? Bool
      let hasRawCoords = raw == "mac_act" && arguments["ref"] == nil && (arguments["x"] != nil || arguments["y"] != nil)
      let chatThread = owner ?? agentTabs.hub?.runs.first { $0.taskID == id }?.spec.threadID
      let useBackground: Bool = {
        if let explicitBackground { return explicitBackground }
        guard MacBackground.enabled, !isUnattended(task: id), chatThread != nil, !hasRawCoords else { return false }
        return true
      }()
      let background: MacBackgroundAsk? = useBackground
        ? MacBackgroundAsk(
          thread: chatThread,
          unattended: { [weak self] in self?.isUnattended(task: id) ?? true },
          allowsAll: { [weak self] in self?.allowsAll(task: id) ?? false },
          ask: { [weak self] title, detail, button in
            if let relay { return await relay.confirmAnswer(title, detail, button: button, thread: self?.threadID(forTask: id)) }
            return await MacBackgroundAsk.alert(title, detail, button: button, thread: owner)
          })
        : nil
      if raw == "mac_observe" {
        // An app that holds the person's secrets is refused in the foreground too, before the
        // picture card.
        if let appName = (arguments["app"] as? String)?.trimmingCharacters(in: .whitespaces), !appName.isEmpty,
          let app = try? MacControl.app(named: appName)
        {
          try MacControl.refuseSecrets(app, appName: app.localizedName ?? appName)
        }
        // Background work refused (off, stopped, unattended, a refused app) asks nothing, not even
        // for the picture: the refusal comes before any card.
        if let background, let appName = (arguments["app"] as? String)?.trimmingCharacters(in: .whitespaces),
          !appName.isEmpty
        {
          let app = try MacControl.app(named: appName)
          try MacBackground.shared.mayUse(
            app, appName: app.localizedName ?? appName, task: id, unattended: background.unattended())
        }
        // A picture of another app leaves this Mac. The control list is a read. The picture asks.
        if arguments["picture"] as? Bool == true {
          let appName = (arguments["app"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
          let named = appName.isEmpty ? "the front window" : "“\(appName)”"
          let decision = try ApprovalDoor.answer(
            .init(.effect(.unknown), standing(task: id, else: relay?.standing ?? .noChat(present: true))),
            facts: .init(
              secureField: false, botCheck: false, pays: .no, covered: false, path: nil, hostKeyChanged: nil,
              runsAnything: false, ref: "")).decision()
          if decision != .auto {
            guard let relay else { throw BrokError.invalid(ActionAdmission.needsPerson) }
            let human = await relay.confirmAnswer(
              "Brok wants to take a picture of \(named)",
              "The picture goes to this task.",
              thread: owner)
            guard human == .yes else {
              throw BrokError.invalid(human == .no ? ActionAdmission.declined : ActionAdmission.needsPerson)
            }
          }
        }
        let observed = try await MacControl.shared.observe(arguments, taskID: id, background: background)
        if background != nil {
          agentTabs.relabelLast(task: id, tool: raw, "Looked at \(observed["app"] as? String ?? "an app") in the background")
        }
        // A Mac app's window (Mail, Messages or any other) holds the person's data: it marks the chat.
        guard notePersonalRead(task: id) else { throw BrokError.invalid(Self.personalMarkWithheld) }
        return observed
      }
      let describe: (RelayAutonomy.MacStep) -> String = {
        background != nil ? MacBackgroundPolicy.describe($0) : RelayToolHost.describe($0)
      }
      func door(_ step: RelayAutonomy.MacStep, _ standing: ApprovalDoor.Standing) -> ApprovalDoor.Answer {
        ApprovalDoor.answer(
          .init(.macStep(step), standing),
          facts: .init(
            secureField: false, botCheck: false, pays: .no, covered: false, path: nil, hostKeyChanged: nil,
            runsAnything: ApprovalDoor.runsAnything(app: step.app), ref: ""))
      }
      let policy: ((RelayAutonomy.MacStep) async throws -> RelayAutonomy.Decision)?
      if let background {
        // A background step follows the person's level like a foreground one; an unattended run
        // is refused, since nobody is there to answer.
        policy = { step in
          judged = step
          guard !background.unattended() else { throw BrokError.invalid(MacBackgroundPolicy.unattended) }
          let standing = self.standing(task: id, else: RelayOrchestrator.standing(relay, present: true))
          var decision = try door(step, standing).decision()
          if decision == .auto, let relay, standing.level != .proactive {
            guard await relay.settleConsent(thread: owner) else { throw BrokError.invalid(RelayOrchestrator.stoppedStep) }
            decision = try door(step, relay.standing(present: true)).decision()
          }
          return decision
        }
      } else if taskStandsProactive(id) {
        policy = { step in
          judged = step
          return try door(step, .proactiveTask(present: true)).decision()
        }
      } else {
        // Relay's run and the runs it started: Autopilot decides, and questions show in its panel.
        policy = relay.map { relay in { step in
          judged = step
          var decision = try door(step, relay.standing).decision()
          // The one-time consent card only before a routine step; its answer may be Ask
          // before every step, so the step is judged again.
          if decision == .auto {
            guard await relay.settleConsent(thread: owner) else { throw BrokError.invalid(RelayOrchestrator.stoppedStep) }
            decision = try door(step, relay.standing).decision()
          }
          return decision
        } }
      }
      let result = try await MacControl.shared.act(arguments, taskID: id, stillAllowed: { [weak self] in
          self?.tasks[id]?.allowMac == true
        }, onDecision: { [weak self] decision in
          if let context, self?.recordBehavior(context, .permissionAnswered, operationID: operationID, tool: .macAct,
                                              decision: decision) != true {
            throw BrokError.invalid("The Mac action was not run because its approval could not be recorded.")
          }
          if let relay, let step = judged { relay.note(describe(step), RelayOrchestrator.how(decision)) }
        },
        policy: policy,
        ask: relay.map { relay in { [weak self] in
          // A step only Every step stops: the card offers Only risky steps in place.
          let title: String = $0
          let detail: String = $1
          var routine = false
          if !relay.autopilot, let step = judged {
            routine = door(step, relay.standing.atRiskyOnly).runs
          }
          return await relay.confirmAnswer(title, detail, thread: self?.threadID(forTask: id), routine: routine)
        } },
        background: background,
        secureCard: { target, kind in try await self.macSecureCard(target, kind: kind, task: id) })
      // The step list says what happened: “Clicked “Send” in Mail”, or “Pressed “Save” in Notes,
      // in the background”.
      if let step = judged {
        agentTabs.relabelLast(
          task: id, tool: raw,
          background != nil
            ? MacBackgroundPolicy.describe(step, inserted: result["inserted"] as? Bool == true) : RelayToolHost.describe(step))
      }
      if relay != nil { GuideCenter.shared.record(.macStepStarted) }
      return result
    }
    // Mail and Messages (Marketplace › On this Mac): Brok's run only, refused by place, asked on
    // its card before anything is sent, moved or deleted (BrowserModel.connectionCall).
    if Connections.toolNames.contains(raw) {
      return try await connectionCall(
        raw, request["arguments"] as? [String: Any] ?? [:], taskID: id, task: task, operationID: operationID)
    }
    // Calendar, Reminders, Contacts and Notes (Marketplace › On this Mac): Brok's own run only,
    // inside the assistant's places, while the task may use Mac apps, each call through
    // ApprovalDoor.answer.
    if let connection = NativeConnection.of(tool: raw) {
      guard task.allowRelay, relayTask(id, task) != nil else {
        throw BrokError.invalid("\(connection.label) is only available to Brok.")
      }
      if let refusal = assistantRefusal(connection.place, taskID: id) { throw BrokError.invalid(refusal) }
      guard task.allowMac else { throw BrokError.invalid("Mac automation unavailable") }
      if let use = MacUse.of(tool: raw) { try await macUseGate(use, taskID: id) }
      return try await nativeConnectionCall(
        raw, connection, request["arguments"] as? [String: Any] ?? [:], taskID: id, operationID: operationID)
    }
    // A plugin tool: Relay's run (and a hand-off's own, for servers connected by address only),
    // by the risk its manifest declares, recorded like a Mac step.
    if raw.contains("__"), let plugin = PluginHost.shared.tool(raw) {
      let connection = PluginHost.shared.isConnection(plugin.package)
      guard task.allowRelay || (connection && isHandoffTask(id)), let relay = RelayOrchestrator.shared else {
        throw BrokError.invalid("Plugin tools are only available to Brok.")
      }
      // A server connected by address (Marketplace › Your apps): only for an assistant that may
      // use connected apps (AssistantScope), refused before any card.
      if connection, let refusal = assistantRefusal(.connectedApps, taskID: id) {
        throw BrokError.invalid(refusal)
      }
      let arguments = request["arguments"] as? [String: Any] ?? [:]
      // The gate reads the server's own tool name too (`gateName`), and a connection's stamp
      // names the server tool, so a review that moves a local name to another tool is a change.
      let pluginEffect = ApprovalGate.pluginEffect(name: plugin.tool.gateName, declared: plugin.tool.risk) ?? .unknown
      let stampName = { (tool: PluginManifest.Tool) in connection ? tool.name + ">" + tool.serverName : tool.name }
      let pluginStamp = ApprovalGate.pluginStamp(name: stampName(plugin.tool), risk: plugin.tool.risk.rawValue)
      let pluginIntent = ApprovalGate.record(
        ApprovalGate.GateAction(kind: "plugin", elementID: raw, pageVersion: pluginStamp, site: nil),
        effect: pluginEffect, mint: { UUID().uuidString })
      // A read is a read-rated tool whose name raises nothing.
      let reads = ApprovalGate.pluginEffect(name: plugin.tool.gateName, declared: plugin.tool.risk, effect: .read) == .read
      let appKey = "mcp:" + plugin.package.id
      // Every assistant reads a connected server; only one assigned to act in it changes anything.
      let actRefusal = { [self] in
        connection && !reads
          ? assistantActRefusal(key: AssistantScope.connectionAppKey(plugin.package.id), app: plugin.manifest.name, taskID: id) : nil
      }
      if let refusal = actRefusal() { throw BrokError.invalid(refusal) }
      if connection { appRunState(id) }
      // A connection's run follows its own standing, unattended or not (a webhook's included).
      let judge = { () throws -> RelayAutonomy.Decision in
        try ApprovalDoor.answer(
          .init(.plugin(name: plugin.tool.gateName, declared: plugin.tool.risk),
                self.isHandoffTask(id) ? relay.standing(present: !self.isUnattended(task: id)) : relay.standing),
          facts: .init(
            secureField: false, botCheck: false, pays: .no, covered: false, path: nil, hostKeyChanged: nil,
            runsAnything: false, ref: "")
        ).decision()
      }
      var decision = try judge()
      // The one-time consent card only before a routine step, then judged again.
      if decision == .auto {
        guard await relay.settleConsent(thread: threadID(forTask: id)) else { throw BrokError.invalid(RelayOrchestrator.stoppedStep) }
        decision = try judge()
      }
      let human: ApprovalGate.HumanAnswer
      if decision == .auto {
        human = .yes
      } else {
        // The card names the server's own tool when it differs, and when a name raised a
        // read-rated tool, says what the raised effect may do instead of "Nothing is changed".
        var card = ApprovalCopy.plugin(
          name: plugin.manifest.name,
          tool: plugin.tool.remote.map { "\(plugin.tool.name) (server: \($0))" } ?? plugin.tool.name,
          risk: plugin.tool.risk)
        if plugin.tool.risk == .read, !reads { card.detail = ApprovalGate.askLine(pluginEffect) }
        human = await relay.confirmAnswer(card.title, card.detail, thread: threadID(forTask: id),
                                           more: ApprovalCopy.details(arguments), moreName: "the details")
      }
      let allowed = human == .yes
      if let context = behaviorContexts[id], !recordBehavior(
        context, .permissionAnswered, operationID: operationID, tool: .plugin,
        decision: decision == .auto ? .allowedByAutopilot : allowed ? .allowedOnce : .denied)
      {
        throw BrokError.invalid("The plugin tool was not run because its approval could not be recorded.")
      }
      relay.note("\(plugin.manifest.name): \(plugin.tool.name.replacingOccurrences(of: "_", with: " "))",
                 decision == .auto ? .auto : allowed ? .allowed : .declined)
      // Read the tool again. The stamp is its name and declared risk now, not the one stored above.
      guard let fresh = PluginHost.shared.tool(raw) else {
        throw BrokError.invalid(ActionAdmission.pageChanged)
      }
      let liveStamp = ApprovalGate.pluginStamp(name: stampName(fresh.tool), risk: fresh.tool.risk.rawValue)
      let liveEffect = ApprovalGate.pluginEffect(name: fresh.tool.gateName, declared: fresh.tool.risk) ?? .unknown
      guard ApprovalGate.beforeInput(
        intent: pluginIntent, answer: human, liveElement: raw, liveVersion: liveStamp, liveEffect: liveEffect)
      else {
        throw BrokError.invalid(ActionAdmission.blocked(
          answer: human, decision: decision, effectChanged: liveEffect != pluginEffect))
      }
      guard tasks[id]?.finished == false else { throw BrokError.invalid("The task ended while awaiting approval") }
      // Asked again: the assistant's assignments may have changed while the card waited.
      if let refusal = actRefusal() { throw BrokError.invalid(refusal) }
      if connection, let refusal = assistantRefusal(.connectedApps, taskID: id) { throw BrokError.invalid(refusal) }
      if connection {
        // An app's data is the person's: a chat that used a connection never reaches Brok's
        // computer (personal reads), so the mark is saved before the call, read or write.
        guard notePersonalRead(task: id) else { throw BrokError.invalid(Self.personalMarkFailed) }
        tasks[id]?.appsUsed.insert(appKey)
      }
      return try await PluginHost.shared.call(raw, arguments)
    }
    // The person's connected apps (ComposioApps): every assistant's run, its hand-offs included,
    // inside its assistant's places; writes only where it is assigned to act.
    if ConnectedApps.toolNames.contains(raw) {
      guard task.allowRelay || isHandoffTask(id), RelayOrchestrator.shared != nil else {
        throw BrokError.invalid("Connected apps are only available to Brok's assistants.")
      }
      if let refusal = assistantRefusal(.connectedApps, taskID: id) { throw BrokError.invalid(refusal) }
      return try await connectedApp(
        raw, task: id, operationID: operationID, arguments: request["arguments"] as? [String: Any] ?? [:])
    }
    // Team tools (PeerTools): only a task Peers registered holds them; Peers checks every call.
    if PeerTools.names.contains(raw) {
      let call = try PeerTools.parse(raw, request["arguments"] as? [String: Any] ?? [:]).mapError { BrokError.invalid($0.text) }.get()
      let reply = await Peers.shared.handle(call, task: id)
      if reply.isError { throw BrokError.invalid(reply.text) }
      return ["result": reply.text]
    }
    // A hand-off's own run hands part of its task on as its target, from its chat; it holds none
    // of Relay's other tools, and the chain's rules decide (RelayToolHost.handOff).
    if RelayTools.teamNames.contains(raw), let relay = RelayOrchestrator.shared,
      let run = relay.agent.hub.runs.first(where: { $0.taskID == id }), run.spec.initiator == .handoff
    {
      let args = request["arguments"] as? [String: Any] ?? [:]
      if raw == "channel_say" { return try await relay.tools.channelSay(args, handoffChat: run.spec.threadID) }
      if raw == "swarm_start" { return try await relay.tools.swarmStart(args, handoffChat: run.spec.threadID) }
      return try await relay.tools.handOff(args, handoffChat: run.spec.threadID)
    }
    // A hand-off's own run and its team room: the host finds the seat from the run (Rooms).
    if RelayTools.roomNames.contains(raw) {
      guard let relay = RelayOrchestrator.shared,
        let run = relay.agent.hub.runs.first(where: { $0.taskID == id }), run.spec.initiator == .handoff
      else { throw BrokError.invalid("Only an assistant working on a hand-off has a team room.") }
      return try relay.roomTool(raw, request["arguments"] as? [String: Any] ?? [:], seatThread: run.spec.threadID)
    }
    // Live `tools_more` query: merges built-in hidden groups with runtime capabilities in `CapabilityHost`.
    if raw == ToolGroups.moreTool {
      guard task.allowRelay else {
        throw BrokError.invalid("Brok’s tools are only available to Brok.")
      }
      CapabilityHost.shared.attach(library: library)
      let args = request["arguments"] as? [String: Any] ?? [:]
      return try ToolGroups.more(
        args,
        reachable: ToolGroups.reachable(RelayTools.tools),
        extraGroups: CapabilityHost.shared.dynamicGroups(),
        extraSchemas: CapabilityHost.shared.dynamicToolSchemas()
      )
    }
    // Relay's orchestration tools and live runtime capabilities (`cap:<slug>.<action>`).
    if RelayTools.names.contains(raw) || RelayTools.teamNames.contains(raw) || CapabilitySpec.parseToolName(raw) != nil {
      guard task.allowRelay, let relay = RelayOrchestrator.shared else {
        throw BrokError.invalid("Brok’s tools are only available to Brok.")
      }
      return try await relay.tools.call(raw, request["arguments"] as? [String: Any] ?? [:], thread: threadID(forTask: id))
    }
    // Brok's own settings, when the user asks (AgentSettings): no tab and no website action.
    if ToolSchema.settingsToolNames.contains(raw) {
      let args = request["arguments"] as? [String: Any] ?? [:]
      let relay = relayTask(id, task) ?? RelayOrchestrator.shared
      let settingAction = args["action"] as? String ?? ""
      let decision = try ApprovalDoor.answer(
        .init(.setting(tool: raw, action: settingAction), relay?.standing ?? .noChat(present: true)),
        facts: .init(
          secureField: false, botCheck: false, pays: .no, covered: false, path: nil, hostKeyChanged: nil,
          runsAnything: false, ref: "")
      ).decision()
      if decision == .ask {
        guard let relay else { throw BrokError.invalid(ActionAdmission.needsPerson) }
        let effect = ApprovalGate.settingsEffect(tool: raw, action: settingAction)
        let human = await relay.confirmAnswer(
          "Brok wants to change a setting", ApprovalGate.askLine(effect), thread: threadID(forTask: id))
        guard human == .yes else {
          throw BrokError.invalid(human == .no ? ActionAdmission.declined : ActionAdmission.needsPerson)
        }
      }
      return try AgentSettings.call(raw, args)
    }
    // Files this task downloaded (TaskShelf): their list and extracted text, never a path.
    if raw == "downloads" {
      return try await TaskShelf.shared.call(task: id, arguments: request["arguments"] as? [String: Any] ?? [:])
    }
    // A step only the person can take (PersonStep): a card, answered at once.
    if raw == PersonStep.tool { return try await personStep(request["arguments"] as? [String: Any] ?? [:], task: id) }
    // A CSV, TSV or .xlsx attached to this turn's message (TableQueryHost): a read of that file only.
    if raw == "table_query" {
      return try await tableQuery(task: id, arguments: request["arguments"] as? [String: Any] ?? [:])
    }
    // Brok's computer (ComputerHost): only an assistant's task that may use it; steps inside
    // need no card, and what leaves it (a file, text) goes through ApprovalGate there.
    if ComputerTools.names.contains(raw) {
      // Asked first unless the person's message named it, once the computer could be used at all.
      if ComputerPolicy.isEnabled(), taskAssistant(id)?.open == true, assistantRefusal(.computer, taskID: id) == nil {
        try await macUseGate(.computer, taskID: id)
      }
      return try await ComputerHost.shared.call(raw, request["arguments"] as? [String: Any] ?? [:], task: id, browser: self)
    }
    // An assistant kept off the Web (or this page) reads and acts on no page; finish still ends
    // its turn (AssistantScope, only narrows).
    if raw != "finish", let refusal = assistantRefusal(nil, taskID: id) { throw BrokError.invalid(refusal) }
    // Fast steps and repl programs only click, type, select and scroll, as the isolated tools do;
    // click_point is a click that always asks.
    if task.isolated && !ToolSchema.isolated.contains(raw) && !["do", "repl", "fetch", "page_tool", "click_point"].contains(raw) {
      throw BrokError.invalid("Tool unavailable for isolated tasks")
    }
    let name = [
      "list_tabs": "tabs", "open_tab": "open", "navigate": "go", "fill": "type",
      "close_tab": "close",
    ][raw, default: raw]
    let a = request["arguments"] as? [String: Any] ?? [:]
    // A repl program's steps keep the whole page text: it stays in the program, not the model's context.
    let full = request["repl"] as? Bool == true
    // Screenshots stay available read-only; pages with sensitive fields are refused below (bug 18).
    if WebsiteActions.blockedWhenOff(name) && !task.allowActions {
      throw BrokError.invalid(
        "Website actions are off. Ask the user to enable clicks and typing for a new task.")
    }
    if name == "tabs" {
      // A tab on a Never site is not listed: its title and address stay out too (SiteRules).
      return ["tabs": task.tabs.filter { !$0.hiddenFromAgents }.map { ["tab": $0.id, "title": $0.title, "url": $0.address] }]
    }
    if name == "repl" {
      guard Repl.available, let code = a["code"] as? String else { throw BrokError.invalid("repl is unavailable") }
      let repl = task.repl ?? Repl()
      tasks[id]?.repl = repl
      let tabs = task.tabs.filter { !$0.hiddenFromAgents }.map { ["tab": $0.id, "title": $0.title, "url": $0.address] }
      return await repl.run(code, tab: task.lastTab, tabs: tabs, pages: task.pages) { [weak self] tool, arguments in
        guard let self, let task = self.tasks[id] else { throw BrokError.invalid("The task ended during this operation") }
        return try await self.handle([
          "task": id, "token": task.capability.token, "name": tool, "arguments": arguments, "repl": true,
        ])
      }
    }
    if name == "fetch" {
      return try await fetch(a["url"] as? String ?? "", task: task)
    }
    if name == "open" {
      guard let u = a["url"] as? String else { throw BrokError.invalid("Missing URL") }
      // Removing this check opens an agent tab on the user's store.
      guard AgentTabGate.maySetProxy(
        owner: id, openedWith: false, defaultStore: task.store === WKWebsiteDataStore.default()
      ) else {
        throw BrokError.invalid("An agent tab cannot use the default data store.")
      }
      try Self.check(try BrowserPolicy.url(u), task)
      guard task.tabs.filter({ $0.owner == id }).count < AgentTabPolicy.maxTabs else {
        throw BrokError.invalid(AgentTabPolicy.capMessage())
      }
      try await authorizeSite(u, taskID: id)
      try await useKeptSignIn(u, taskID: id, into: task.store, tool: raw, arguments: a, operationID: operationID)
      task.pass = tasks[id]?.pass
      task.keptAsked = tasks[id]?.keptAsked ?? task.keptAsked
      let tab = BrowserTab(privateMode: task.isolated, owner: id, store: task.store)
      tab.allowsNavigation = task.allows
      tab.assistantBlocks = { [weak self] u in self?.assistantScope(forTask: id)?.scope.blocks(u.absoluteString) == true }
      task.tabs.append(tab)
      tasks[id] = task
      agentTabs.opened(tab, task: id, isolated: task.isolated)
      try tab.navigate(u)
      return try await pageAfter(tab, task: id, full: full)
    }
    if name == "finish" {
      // The prompt offers done or stuck (TaskPrompt); the old word failed still parses, and waiting
      // hands a verification check or sign-in tab back to the person (below). needs_user is refused.
      guard let said = a["outcome"] as? String, let stored = RunRecord.Outcome(reported: said)
      else {
        throw BrokError.invalid(
          "Invalid outcome: finish with done or stuck. A step only the user can take goes to secure_card or person_step, and the task carries on.")
      }
      let outcome = stored.rawValue
      var resultTab: BrowserTab?
      if let result = a["result_tab"] as? String {
        // A name that is not one of this task's tabs (a ref, "page") shows the tab of the latest
        // call instead: refusing it cost agents a turn or two (5 of 16 bench runs). Only this
        // task's tabs can be shown either way.
        resultTab = task.tabs.first { $0.id == result } ?? task.tabs.first { $0.id == task.lastTab }
      }
      // The agent stopped at a verification check: the run says so and its tab offers Hand back.
      // An inline check the agent left alone counts too: the rest of the page was its to do.
      let check = stored == .waiting ? await resultTab?.verificationCheck(anyShown: true) : nil
      // A sign-in page left to the person: its tab offers Sign in as … (PasswordVault.taskAccounts)
      // and Do it myself. The tab is the one the board keeps (AgentTabBoard.finished).
      let own = task.tabs.filter { $0.owner == id }
      let kept = resultTab ?? (own.count == 1 ? own[0] : nil)
      let signIn = stored == .waiting && check == nil && kept?.owner == id ? await kept?.signInHost() : nil
      guard tasks[id]?.finished == false else { throw BrokError.invalid("The task ended during this operation") }
      finishTurn(
        id, outcome: outcome, summary: a["summary"] as? String, result: resultTab, check: check, signIn: signIn,
        source: .agent)
      return ["outcome": outcome, "summary": a["summary"] ?? ""]
    }
    guard let tid = a["tab"] as? String, let tab = task.tabs.first(where: { $0.id == tid }) else {
      throw BrokError.invalid("Tab does not belong to this task")
    }
    // A tab the agent does not own is the user's. Driving it skips the connect proxy.
    // not run on a real Mac. Mac run not verified.
    // Removing this check drives a tab the agent does not own.
    guard AgentTabGate.mayDrive(
      owner: tab.owner,
      task: id,
      defaultStore: tab.web.configuration.websiteDataStore === WKWebsiteDataStore.default()
    ) else {
      throw BrokError.invalid("The agent does not drive a tab it does not own.")
    }
    if takeoverCards.holds(tab) { return ["tab": tid, "person_step": TakeoverCard.held] }
    // Nothing is read or done on a site the person set to Never; leaving it (go, back, close) is.
    if !["go", "back", "close"].contains(name) { try checkSiteRule(tab) }
    switch name {
    case TakeoverCard.tool:
      return askPersonTakeover(tab, task: id, reason: a["reason"] as? String ?? "")
    case "go":
      guard let url = a["url"] as? String else { throw BrokError.invalid("Missing URL") }
      try Self.check(try BrowserPolicy.url(url), task)
      try await authorizeSite(url, taskID: id)
      try await useKeptSignIn(
        url, taskID: id, into: tab.web.configuration.websiteDataStore, tool: raw, arguments: a, operationID: operationID)
      // Its card can wait: a tab the person took over meanwhile is theirs, never driven.
      guard AgentTabGate.mayDrive(
        owner: tab.owner, task: id, defaultStore: tab.web.configuration.websiteDataStore === WKWebsiteDataStore.default())
      else { throw BrokError.invalid("The agent does not drive a tab it does not own.") }
      try tab.navigate(url)
      return try await pageAfter(tab, task: id, full: full)
    case "close":
      guard tab.owner == id else {
        throw BrokError.invalid("Shared personal tabs cannot be closed by an agent")
      }
      tab.discardPage()
      task.tabs.removeAll { $0.id == tid }
      tasks[id] = task
      agentTabs.closed(tid)
      return ["closed": tid]
    case "back":
      // The previous address is known before the page moves. A new site asks. The gate judges
      // the move. WebKit starts the back a moment later; wait for the address or loading to change.
      guard let previous = tab.web.backForwardList.backItem?.url else {
        throw BrokError.invalid("There is no page to go back to.")
      }
      try Self.check(try BrowserPolicy.url(previous.absoluteString), task)
      try await authorizeSite(previous.absoluteString, taskID: id)
      let relay = relayTask(id, tasks[id])
      let standing = self.standing(task: id, else: RelayOrchestrator.standing(relay, present: !isUnattended(task: id)))
      var gate = ApprovalGate.webAction(
        name: "back", arguments: [:], site: previous.host, pageVersion: tab.pageVersion)
      gate.effect = .navigate
      let rule = SiteRules.rule(for: previous.absoluteString)
      // authorizeSite refused a Never site already; the door's siteNever line is the fallback.
      let decision = try ApprovalDoor.answer(
        .init(.action(gate), standing, site: rule),
        facts: .init(
          secureField: false, botCheck: false, pays: .no, covered: false, path: nil, hostKeyChanged: nil,
          runsAnything: false, ref: "")
      ).decision()
      if decision == .ask {
        let askRelay = relay ?? RelayOrchestrator.shared
        guard let askRelay else { throw BrokError.invalid(ActionAdmission.needsPerson) }
        let whereTo = previous.host ?? "the previous page"
        let human = await askRelay.confirmAnswer(
          "Brok wants to go back",
          "This returns to \(whereTo).",
          thread: threadID(forTask: id), effect: .navigate)
        guard human == .yes else {
          throw BrokError.invalid(human == .no ? ActionAdmission.declined : ActionAdmission.needsPerson)
        }
      }
      let before = tab.web.url
      tab.web.goBack()
      for _ in 0..<6 where tab.web.url == before && !tab.web.isLoading {
        try? await Task.sleep(nanoseconds: 50_000_000)
      }
      if let landed = tab.web.url, landed.host != previous.host {
        do {
          try await authorizeSite(landed.absoluteString, taskID: id)
        } catch {
          tab.web.goForward()
          throw error
        }
      }
      return try await pageAfter(tab, task: id, full: full)
    case "wait":
      // The agent asks to let the page finish: a page that updates every 200 ms (progress text, a
      // timer) is not done after 150 ms of quiet, so wait for half a second of it, as before.
      await tab.settle(quiet: 0.5)
      fallthrough
    case "read":
      // A read straight after open waits for the first document instead of failing.
      if a["frame"] == nil && tab.web.isLoading { await tab.settle(limit: 5) }
      return try await pageOutline(tab, task: id, start: a["start"] as? Int ?? 0, frame: a["frame"] as? String)
    case "find":
      // The same read as read (every exclusion and note), answered with the matching rows only.
      if tab.web.isLoading { await tab.settle(limit: 5) }
      let page = try await pageOutline(tab, task: id, start: 0, frame: nil)
      // The find replaced the tab's references: the whole read is the latest page for repl.
      tasks[id]?.pages[tab.id] = AgentPrivacy.sanitize(page) as? [String: Any]
      return PageFind.result(page: page, role: a["role"] as? String, text: a["text"] as? String)
    case "screenshot":
      let shot = try await blankedSnapshot(tab)
      guard tasks[id] != nil else {
        throw BrokError.invalid("The task ended during this operation")
      }
      let png = shot.png
      // The agent's copy is drawn at a size no provider scales down, so click_point's x and y are
      // pixels of the very image the model saw (a Retina picture is twice the view's points).
      let size = PointClick.agentPixels(width: shot.bitmap.pixelsWide, height: shot.bitmap.pixelsHigh)
      guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: size.width, pixelsHigh: size.height, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)
      else { throw BrokError.invalid("Screenshot unavailable") }
      bitmap.size = NSSize(width: size.width, height: size.height)
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
      NSGraphicsContext.current?.imageInterpolation = .high
      shot.image.draw(in: NSRect(x: 0, y: 0, width: size.width, height: size.height))
      NSGraphicsContext.restoreGraphicsState()
      guard let agentPNG = bitmap.representation(using: .png, properties: [:]) else {
        throw BrokError.invalid("Screenshot unavailable")
      }
      // The helper reads at most 2 MB (LocalSocket), so a PNG too big for it goes to the agent
      // as a JPEG, smaller at each step. The chat keeps the full-size PNG.
      var picture = agentPNG, kind = "image/png"
      for quality in [0.85, 0.6, 0.35] where picture.count >= 1_200_000 {
        guard let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: quality]) else { break }
        (picture, kind) = (jpeg, "image/jpeg")
      }
      guard picture.count < 1_200_000 else {
        throw BrokError.invalid("Screenshot exceeds transport limit")
      }
      // The same blanked picture shows in the task's chat.
      if let saved = saveChatPicture(png) { onTaskPicture?(id, saved) }
      var content: [[String: Any]] = [["type": "image", "mimeType": kind, "data": picture.base64EncodedString()]]
      // With Click & type on, the picture serves one click_point, whose x and y are its pixels.
      if task.allowActions {
        notePointShot(
          tab, task: id, before: shot.before, after: shot.after, width: size.width, height: size.height)
        content.append(["type": "text", "text": "\(size.width)×\(size.height) pixels; click_point takes x and y in these pixels."])
      }
      return ["content": content]
    case "page_tool":
      // A page's own tool can change what the page holds: it needs Click & type, like a click.
      guard task.allowActions else {
        throw BrokError.invalid(
          "Website actions are off. Ask the user to enable clicks and typing for a new task.")
      }
      let r = try await pageTool(tab, task: id, arguments: a)
      // Like a click: a site tool can open a dialog, and a later read must not answer it.
      tasks[id]?.consentHosts.insert(tab.verificationHost)
      return r
    case "do":
      guard tab.owner == id else {
        throw BrokError.invalid("Fast steps work only in tabs this task opened.")
      }
      guard FastSteps.available else {
        throw BrokError.invalid("Fast steps are off. The user turns them on in Settings.")
      }
      tasks[id]?.simpleActions = 0
      return try await fastSteps(tab, task: id, arguments: a)
    case "upload":
      // A file the user attached to this turn, into one file field, after its own card (PageUpload.swift).
      let uploaded = try await upload(tab, task: id, arguments: a)
      guard tasks[id] != nil else { throw BrokError.invalid("The task ended during this operation") }
      return ["result": uploaded, "page": try await pageAfter(tab, task: id, full: full)]
    case "secure_card":
      guard let ref = a["ref"] as? String else { throw BrokError.invalid("Missing ref") }
      return try await secureCard(tab, task: id, ref: ref)
    case "click", "type", "select", "hover", "scroll", "key", "click_point":
      // A password, card or code field takes the person's secure card; the model's text is dropped.
      if name == "type", let ref = a["ref"] as? String, await isSecureField(tab, ref: ref) {
        return try await secureCard(tab, task: id, ref: ref)
      }
      // PageKit checks the field's final value too (append and key paths).
      if name == "type", HandBack.containsCardNumber(a["text"] as? String ?? "") {
        throw BrokError.invalid(HandBack.message)
      }
      let r: Any
      let actedHost = tab.verificationHost
      // A spot in a screenshot asks on a card of its own and is never admitted ahead.
      if name == "click_point" {
        r = try await clickPoint(tab, task: id, arguments: a)
      } else {
        r = try await runWebAction(
          name: name, arguments: a, tab: tab, taskID: id, admitted: admitted,
          allowed: { [weak self] in self?.tasks[id] != nil })
      }
      guard tasks[id] != nil else {
        throw BrokError.invalid("The task ended during this operation")
      }
      // Once the agent acts on a site, Brok stops answering overlays there: a later read must not
      // close the dialog its own click opened. A scroll or hover leaves a popup it triggers answered.
      if ["click", "type", "select", "key", "click_point"].contains(name) { tasks[id]?.consentHosts.insert(actedHost) }
      var out: [String: Any] = ["result": r, "page": try await pageAfter(tab, task: id, acting: a, full: full)]
      // Agents did not pick do on their own (0 calls in the 32 bench runs that offered it), so the hint goes where they
      // look every turn: in the result, after three simple steps in a row.
      // Read first, then written, so no statement holds overlapping accesses to `tasks`.
      let simpleActions: Int = ["click", "type", "select"].contains(name) ? (tasks[id]?.simpleActions ?? 0) + 1 : 0
      tasks[id]?.simpleActions = simpleActions
      if (tasks[id]?.simpleActions ?? 0) >= 3, FastSteps.available {
        tasks[id]?.simpleActions = 0
        out["hint"] =
          "Three simple steps in a row. Hand the remaining clear steps on this page to do (goal, inputs, checks): it is much faster than one tool call per step."
      }
      return out
    default: throw BrokError.invalid("Unknown browser tool")
    }
  }
  /// Ends the task's turn with `outcome`, from the agent's finish call or from Brok's own hand-off
  /// of a verification check (`check`, `source` .host): the board keeps `result` as the result tab,
  /// and the run takes the outcome (see AgentHub.complete). With a check the run reads "Needs you:
  /// verification check on …", and the tab offers Take over, then Hand back.
  func finishTurn(
    _ id: String, outcome: String, summary: String?, result: BrowserTab?, check: VerificationCheck? = nil,
    signIn: (host: String, codeOnly: Bool)? = nil, source: AgentHistoryEvent.Source
  ) {
    agentTabs.finished(
      task: id, outcome: outcome, summary: summary, result: result, verification: check?.host, signIn: signIn?.host,
      codeOnly: signIn?.codeOnly ?? false)
    if let run = agentTabs.run(for: id) {
      run.reportedOutcome = RunRecord.Outcome(reported: outcome)
      run.verification = check?.host
      run.recordBehavior(.outcomeReported, source: source, outcome: run.reportedOutcome)
      run.reportedSummary = summary.map { String($0.prefix(600)) }
      // The answer came before finish (WebTaskPrompt), so the run ends here: the model turn after
      // finish was 3-6 s of every web task in the bench. The call can reach this socket before the
      // CLI's output carries the answer, so the run ends 2.5 s later.
      // Ended after this call returns: ending inside it would revoke the task it still writes.
      if let hub = agentTabs.hub {
        run.finishCalled = true
        Task { @MainActor in
          try? await Task.sleep(nanoseconds: 2_500_000_000)
          hub.endAtFinish(run)
        }
      }
    }
    tasks[id]?.finished = true
  }
}
