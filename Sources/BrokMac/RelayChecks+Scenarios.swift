#if DEBUG
import AppKit
import Combine
import Foundation
import BrokKit
import WebKit

/// Relay check scenarios that run inside `SmokeTest.relay`: the S10 origin checks, a burst of
/// messages sent in a row, and the S9 navigation guard.
extension SmokeTest {
  /// Real accepted dispatches through the fake CLI, before the first human send in this check.
  /// No diagnostic event is injected: the evidence comes from each runtime entry point.
  /// Messages sent in a row show as the messages the person wrote, and go as one turn; tags in the
  /// answer become which message each bubble answers.
  @MainActor static func relayBurst(relay: RelayOrchestrator) async throws -> [String] {
    var results: [String] = []
    func check(_ condition: Bool, _ label: String) throws {
      if !condition { throw BrokError.invalid("FAIL: " + label + "\n" + results.joined(separator: "\n")) }
      results.append("PASS: " + label)
    }
    let network = relay.networkOnline
    let quiet = RelayOrchestrator.quietForChecks
    relay.networkOnline = { true }
    RelayOrchestrator.quietForChecks = true
    defer {
      relay.networkOnline = network
      RelayOrchestrator.quietForChecks = quiet
      if relay.working { relay.stopReply() }
    }
    // Files keep the burst in the queue; plain messages would each take a side seat.
    relay.ask("Burst one", interrupt: false)
    relay.ask("Burst two", attachments: [BrokAttachment(title: "Burst note 2", body: "BURST NOTE 2")], interrupt: false)
    relay.ask("Burst three", attachments: [BrokAttachment(title: "Burst note 3", body: "BURST NOTE 3")], interrupt: false)
    try check(relay.pending == ["Burst two", "Burst three"], "Messages sent during a reply wait together, in order")
    let deadline = Date().addingTimeInterval(20)
    while (relay.working || !relay.pending.isEmpty) && Date() < deadline { try await Task.sleep(nanoseconds: 50_000_000) }
    try check(!relay.working && relay.pending.isEmpty, "The burst's turn ended")
    let people: [String] = relay.transcript.filter { $0.role == "you" }.map(\.text)
    try check(Array(people.suffix(3)) == ["Burst one", "Burst two", "Burst three"], "Each message of a burst is its own bubble")
    try check(!people.contains { $0.contains("sent these messages") || $0.contains("[reply") }, "The prompt never shows as the person's words")

    let numbered = relay.transcript.filter { $0.role == "you" }.suffix(2).map(\.burstIndex)
    try check(numbered == [1, 2], "A burst's messages keep the numbers the model read")
    var messages = [
      AgentMessage(id: "one", role: "you", text: "One", burstIndex: 1), AgentMessage(id: "two", role: "you", text: "Two", burstIndex: 2),
      AgentMessage(role: "assistant", text: "[reply 2] For two\n\n[reply 1] For one\n\n[reply 9] Past the end"),
    ]
    RelayOrchestrator.land(nil, plan: nil, in: &messages)
    try check(messages[2].text == "Past the end\n\nFor one\n\nFor two", "Tagged replies land in send order with the newest answer last")
    try check(messages[2].replies == ["1": "one", "2": "two"], "A saved reply keeps which message each bubble answers")
    var lone = [AgentMessage(id: "one", role: "you", text: "One"), AgentMessage(role: "assistant", text: "[reply 1] Hi")]
    RelayOrchestrator.land(nil, plan: nil, in: &lone)
    try check(lone[1].text == "Hi" && lone[1].replies == nil, "After one message the answer needs no quote")
    // An interrupted message left unanswered above the burst: [1] is still the burst's first.
    var interrupted = [
      AgentMessage(id: "before", role: "you", text: "Before"),
      AgentMessage(id: "b", role: "you", text: "B", burstIndex: 1), AgentMessage(id: "c", role: "you", text: "C", burstIndex: 2),
      AgentMessage(role: "assistant", text: "[reply 1] For B"),
    ]
    RelayOrchestrator.land(nil, plan: nil, in: &interrupted)
    try check(interrupted[3].replies == ["0": "b"], "A tag names the burst's message, not one above it")
    try check(AgentMessage.burst(before: 1, in: interrupted).isEmpty, "A message sent alone has no burst")
    try check(RelaySteering.prompt(["x", "y"]).contains("[2] y"), "The numbers match the messages shown")
    return results
  }

  @MainActor static func relayS10Origins(
    browser: BrowserModel, relay: RelayOrchestrator, record: (String) -> [String: Any]?
  ) async throws -> [String] {
    var results: [String] = []
    func check(_ condition: Bool, _ label: String) throws {
      if !condition { throw BrokError.invalid("FAIL: " + label + "\n" + results.joined(separator: "\n")) }
      results.append("PASS: " + label)
    }
    func idle() async throws {
      let deadline = Date().addingTimeInterval(15)
      while relay.working && Date() < deadline { try await Task.sleep(nanoseconds: 50_000_000) }
      guard !relay.working else { throw BrokError.invalid("FAIL: S10 origin fixture did not finish") }
    }
    let guide = GuideCenter.shared
    let hints = HintCenter.shared
    let network = relay.networkOnline
    let learns = relay.learnsOverride
    let reminders = relay.reminders
    let quiet = RelayOrchestrator.quietForChecks
    relay.networkOnline = { true }
    relay.learnsOverride = false
    RelayOrchestrator.quietForChecks = true
    defer {
      relay.networkOnline = network
      relay.learnsOverride = learns
      relay.updateReminders { $0 = reminders }
      RelayOrchestrator.quietForChecks = quiet
      for item in relay.held where item.message.text.contains("S10 origin") { relay.discardHeld(item.id) }
      if relay.working { relay.stopReply() }
    }
    // The fresh nonpersistent center must not inherit personal message days.
    guard !RelayOrchestrator.persists, hints.messageEvidenceForChecks.days.isEmpty,
      hints.messageEvidenceForChecks.inWindow == 0, !guide.state.done.contains(.ask)
    else { throw BrokError.invalid("FAIL: S10 teaching fixtures inherited personal progress") }

    let access = OutsideAgents(root: browser.library.root, browser: browser)
    guard access.makeOffer(name: "S10 origin app", sites: "", actions: false, localHosts: "", days: 1, relay: true) == nil,
      let code = access.offer?.code else { throw BrokError.invalid("FAIL: S10 origin pairing offer") }
    _ = await access.respond(["op": "pair", "code": code])
    guard let token = access.grants.first(where: { $0.name == "S10 origin app" })?.token else {
      throw BrokError.invalid("FAIL: S10 origin app did not pair")
    }
    _ = await access.respond(["op": "relay_ask", "token": token, "text": "WARM PING S10 origin paired app", "wait": 10])
    try await idle()
    let pairedDelivered = (record("prompt")?["prompt"] as? String)?.contains("S10 origin paired app") == true
    // All three calls happen before dispatch can suspend: the latter two are queued. Removing
    // the human message must also remove its teaching evidence while the app's request remains.
    relay.ask("WARM PING S10 origin external seed", inWindow: false, userMessage: false)
    relay.ask("WARM PING S10 origin queued human removed", attachments: [BrokAttachment(title: "S10 note", body: "S10 NOTE 6620")],
              interrupt: false)
    relay.ask("WARM PING S10 origin queued app kept", interrupt: false, inWindow: false, userMessage: false)
    relay.removePending(at: 0)
    try await idle()
    let queuedPrompt = record("prompt")?["prompt"] as? String ?? ""
    try check(pairedDelivered && queuedPrompt.contains("S10 origin queued app kept")
      && !queuedPrompt.contains("queued human removed") && !guide.state.done.contains(.ask)
      && hints.messageEvidenceForChecks.inWindow == 0 && hints.messageEvidenceForChecks.days.isEmpty,
      "Paired apps and retained external queues do not teach that a person sent a message")

    let scheduled = RelayReminder(text: "WARM PING S10 origin scheduled", due: Date().addingTimeInterval(-1), action: true)
    relay.updateReminders { $0 = [scheduled] }
    relay.tick()
    // The run is written to the work ledger first, then it starts.
    let written = Date().addingTimeInterval(10)
    while (record("prompt")?["prompt"] as? String)?.contains("S10 origin scheduled") != true, Date() < written {
      try await Task.sleep(nanoseconds: 50_000_000)
    }
    try await idle()
    try check((record("prompt")?["prompt"] as? String)?.contains("S10 origin scheduled") == true
      && !guide.state.done.contains(.ask) && hints.messageEvidenceForChecks.inWindow == 0
      && hints.messageEvidenceForChecks.days.isEmpty,
      "Accepted scheduled turns do not advance the guide or message-day teaching")

    relay.networkOnline = { false }
    relay.ask("WARM PING S10 origin held app first", inWindow: false, userMessage: false)
    relay.ask("WARM PING S10 origin held human removed")
    relay.ask("WARM PING S10 origin held app last", inWindow: false, userMessage: false)
    guard let removed = relay.held.first(where: { $0.message.text.contains("held human removed") }) else {
      throw BrokError.invalid("FAIL: S10 held human fixture missing")
    }
    relay.discardHeld(removed.id)
    relay.networkOnline = { true }
    relay.releaseHeld()
    try await idle()
    let heldPrompt = record("prompt")?["prompt"] as? String ?? ""
    try check(heldPrompt.contains("S10 origin held app last") && !heldPrompt.contains("held human removed")
      && relay.held.isEmpty && !guide.state.done.contains(.ask)
      && hints.messageEvidenceForChecks.inWindow == 0 && hints.messageEvidenceForChecks.days.isEmpty,
      "Held messages retain their own origin through discard, release and queued delivery")

    guard let controller = RelayController.shared, !controller.inWindow else {
      throw BrokError.invalid("FAIL: S10 expected the global bar send entry point")
    }
    controller.sendFromBar("WARM PING S10 origin real bar send")
    try await idle()
    let barDay = hints.messageEvidenceForChecks.days
    let barAccepted = guide.state.done.contains(.ask) && guide.state.done.contains(.anywhere)
      && barDay.count == 1 && hints.messageEvidenceForChecks.inWindow == 0
    relay.networkOnline = { false }
    relay.ask("WARM PING S10 origin held window send")
    let waitingDidNotCount = hints.messageEvidenceForChecks.inWindow == 0
    relay.networkOnline = { true }
    relay.releaseHeld()
    try await idle()
    try check(barAccepted && waitingDidNotCount && hints.messageEvidenceForChecks.inWindow == 1
      && hints.messageEvidenceForChecks.days == barDay && relay.held.isEmpty,
      "A real bar send records a message day; an in-window held send counts only on accepted release")

    results += try await conversationalWelcome(browser: browser, relay: relay, record: record)
    return results
  }

  /// S9 navigation through the real public entry points and fake CLI. File gates hold a routed
  /// request and a reply at observable points, so the checks do not depend on a timing race.
  @MainActor static func relayS9Navigation(
    browser: BrowserModel, agent: AgentModel, relay: RelayOrchestrator, folder: URL,
    record: (String) -> [String: Any]?
  ) async throws -> [String] {
    var results: [String] = []
    func check(_ condition: Bool, _ label: String) throws {
      if !condition { throw BrokError.invalid("FAIL: " + label + "\n" + results.joined(separator: "\n")) }
      results.append("PASS: " + label)
    }
    func waitFor(_ seconds: Double, _ condition: () -> Bool) async throws {
      let deadline = Date().addingTimeInterval(seconds)
      while !condition() && Date() < deadline { try await Task.sleep(nanoseconds: 50_000_000) }
    }
    /// The fake CLI's whole log (`record` finds only the last of a key), for a failure's detail.
    func records() -> [[String: Any]] {
      ((try? String(contentsOf: folder.appendingPathComponent("log.jsonl"), encoding: .utf8)) ?? "").split(separator: "\n").compactMap {
        try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
      }
    }
    let projectFolder = folder.appendingPathComponent("s9-project", isDirectory: true)
    try FileManager.default.createDirectory(at: projectFolder, withIntermediateDirectories: true)
    let project = Project(name: "S9 navigation fixture", path: projectFolder.path)
    let routeGate = folder.appendingPathComponent("s9-route-release")
    let replyGate = folder.appendingPathComponent("s9-reply-release")
    try? FileManager.default.removeItem(at: routeGate)
    try? FileManager.default.removeItem(at: replyGate)
    let originalSelection = agent.openThreadItem(agent.conversationID)
    let originalDraft = agent.draft
    let originalSection = browser.section
    let originalView = BrokSurface.main.view
    let originalSurfaceDraft = BrokSurface.main.draft
    let originalProjects = browser.projects
    let quietBefore = RelayOrchestrator.quietForChecks
    let argumentDefaults = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
    let optionsBefore = ComposerContext.shared.taskOptionsThreadID
    var fixtureThreads: [String] = []
    RelayOrchestrator.quietForChecks = true
    // Feature switches live in GateSettings, which a check keeps in memory; put back after.
    let routingBefore = GateSettings.shared.object(forKey: FeaturePolicy.key(.routing))
    GateSettings.shared.set(true, forKey: FeaturePolicy.key(.routing))
    browser.projects.append(project)
    defer {
      // A failed assertion releases/stops only these fixtures, never another run.
      try? Data().write(to: routeGate)
      try? Data().write(to: replyGate)
      for id in fixtureThreads { if let run = agent.hub.run(for: id) { agent.hub.stop(run) } }
      browser.projects = originalProjects
      if let originalSelection { BrokRouter.direct { agent.openConversation(originalSelection) } }
      else { agent.clear(); agent.draft = originalDraft }
      BrokSurface.main.view = originalView
      BrokSurface.main.draft = originalSurfaceDraft
      browser.section = originalSection
      ComposerContext.shared.taskOptionsThreadID = optionsBefore
      RelayOrchestrator.quietForChecks = quietBefore
      UserDefaults.standard.setVolatileDomain(argumentDefaults, forName: UserDefaults.argumentDomain)
      GateSettings.shared.set(routingBefore, forKey: FeaturePolicy.key(.routing))
    }

    // An established direct run stays alive with its browser capability when New Task Here
    // changes the selected thread. Its unsent follow-up remains with the thread being left.
    let workingID = try await agent.dispatch("SLOW S9 direct run", into: nil,
      as: AgentModel.DispatchTarget(mode: .answer, provider: .claude))
    fixtureThreads.append(workingID)
    guard let working = agent.hub.run(for: workingID) else { throw BrokError.invalid("FAIL: S9 direct run did not start") }
    BrokRouter.open(threadID: workingID)
    agent.draft = "S9 follow-up stays with the working task"
    let workingTranscript = working.transcript
    DestinationPicker.startTask(in: project, agent: agent, browser: browser)
    let newTaskID = agent.conversationID
    fixtureThreads.append(newTaskID)
    let newTaskOpened = newTaskID != workingID && agent.mode == .project && agent.projectID == project.id
      && agent.draft.isEmpty && agent.messages.isEmpty && agent.openThreads.contains(newTaskID)
      && browser.section == ShellSection.thread && ComposerContext.shared.taskOptionsThreadID == newTaskID
    let workingPreserved = working.isActive && agent.hub.run(for: workingID) === working
      && working.transcript == workingTranscript && browser.tasks[working.taskID] != nil
      && agent.openThreadItem(workingID)?.draft == "S9 follow-up stays with the working task"
    agent.hub.stop(working)
    try await waitFor(5) { !working.isActive }
    try check(newTaskOpened && workingPreserved,
      "New Task Here opens an empty direct task and preserves the established run, capability and old draft")

    // A real no-tool routing request reaches the helper and waits there. Both New Task entry
    // points reject the switch; releasing the helper proves the original request still sends.
    agent.provider = .claude
    agent.mode = .auto
    agent.draft = "S9 ROUTE GUARD original request"
    let routedThread = agent.conversationID
    let tabsBeforeRouting = agent.openThreads
    agent.send()
    try await waitFor(10) { record("s9_route_received") != nil }
    let acceptedRoute = record("s9_route_received") != nil && agent.choosingDestination
    DestinationPicker.show(browser: browser, agent: agent, newTask: true)
    DestinationPicker.close()
    DestinationPicker.startTask(in: project, agent: agent, browser: browser)
    let routingKept = agent.choosingDestination && agent.conversationID == routedThread
      && agent.mode == .auto && agent.draft == "S9 ROUTE GUARD original request" && agent.openThreads == tabsBeforeRouting
    let beforeGate = records().count
    let gateOpened = Date()
    try Data().write(to: routeGate)
    try await waitFor(15) {
      agent.hub.latest(for: routedThread)?.record.outcome == .done && !agent.choosingDestination
    }
    let afterGate = records().dropFirst(beforeGate).map { $0.keys.sorted().joined(separator: "+") }.joined(separator: ",")
    let routedMessages = agent.hub.latest(for: routedThread)?.transcript ?? []
    let originalSent = routedMessages.contains { $0.role == "you" && $0.text == "S9 ROUTE GUARD original request" }
      && routedMessages.last?.text == "child says hi"
    try check(acceptedRoute && routingKept && originalSent,
      "New Task rejects an accepted routing request without cancelling it; the original request still completes"
        + (acceptedRoute && routingKept && originalSent ? "" : " (accepted \(acceptedRoute), kept \(routingKept), "
          + "sent \(originalSent), outcome \(agent.hub.latest(for: routedThread).map { "\($0.record.outcome)" } ?? "none"), "
          + "phase \(agent.hub.latest(for: routedThread)?.phase ?? "none"), choosing \(agent.choosingDestination), "
          + "waited \(Int(Date().timeIntervalSince(gateOpened)))s, after gate [\(afterGate)], "
          + "fake CLI \(agent.hub.latest(for: routedThread)?.spec.executable == folder.appendingPathComponent("claude").path), "
          + "exec \(agent.hub.latest(for: routedThread)?.spec.executable ?? "none"), pinned \(agent.available[.claude] ?? "none"), "
          + "runs \(agent.hub.runs.filter { $0.spec.threadID == routedThread }.map { "\($0.record.outcome)/\($0.phase)/\($0.transcript.count)" }), "
          + "log pids \(records().dropFirst(beforeGate).compactMap { ($0["cli_boot"] ?? $0["cli_start"] ?? $0["s9_route_child_done"]).map { "\($0)" } }), "
          + "last \(routedMessages.last.map { "\($0.role): \($0.text.prefix(80))" } ?? "none"))"))

    // Make a real saved Brok chat, then hold a reply in a new one. History opens the old chat
    // read-only; neither the live thread identity nor either transcript is moved or rewritten.
    relay.ask("WARM PING S9 saved chat")
    try await waitFor(10) { !relay.working }
    let pastID = relay.threadID
    let pastMessages = relay.transcript
    relay.newChat()
    let liveID = relay.threadID
    fixtureThreads.append(liveID)
    relay.ask("S9 LIVE REPLY")
    try await waitFor(10) { record("s9_reply_received") != nil }
    guard let live = relay.run else { throw BrokError.invalid("FAIL: S9 live reply did not start") }
    let liveMessages = relay.transcript
    let selectedDuringReply = agent.conversationID
    BrokSurface.main.draft = "S9 draft stays in the current chat"
    BrokRouter.open(threadID: pastID)
    let readParts = [
      BrokSurface.main.view == .pastChat(pastID), relay.threadID == liveID, relay.run === live,
      relay.transcript == liveMessages, agent.openThreadItem(pastID)?.messages == pastMessages,
      agent.conversationID == selectedDuringReply, BrokSurface.main.draft == "S9 draft stays in the current chat",
    ]
    let readOnly = readParts.allSatisfy { $0 }
    let liveCounts = "\(liveMessages.count)→\(relay.transcript.count)"
    BrokRouter.backToChat()
    let returnedToLive = BrokSurface.main.view == .chat && relay.run === live && relay.threadID == liveID
    BrokRouter.open(threadID: pastID)
    try Data().write(to: replyGate)
    try await waitFor(10) { !relay.working }
    let stayParts = [
      relay.threadID == liveID, relay.transcript.last?.text == "S9 live reply finished",
      agent.openThreadItem(pastID)?.messages == pastMessages,
    ]
    let replyStayed = stayParts.allSatisfy { $0 }
    let lastAfterReply = relay.transcript.last.map { "\($0.role): \($0.text.prefix(60))" } ?? "none"
    BrokRouter.open(threadID: pastID)
    // One conversation: after the reply too, the earlier chat only opens to read.
    let resumeParts = [
      BrokSurface.main.view == .pastChat(pastID), relay.threadID == liveID,
      agent.openThreadItem(pastID)?.messages == pastMessages,
    ]
    let resumedAfter = resumeParts.allSatisfy { $0 }
    func bits(_ parts: [Bool]) -> String { parts.map { $0 ? "1" : "0" }.joined() }
    let passed = !pastMessages.isEmpty && readOnly && returnedToLive && replyStayed && resumedAfter
    try check(passed,
      "Opening a past Brok chat during a live reply is read-only; the reply stays put, and afterwards it still only opens to read"
        + (passed ? "" : " (past \(pastMessages.count), read \(bits(readParts)) live \(liveCounts), returned \(returnedToLive), "
          + "stayed \(bits(stayParts)) last \(lastAfterReply), resumed \(bits(resumeParts)) view \(BrokSurface.main.view), "
          + "working \(relay.working))"))
    for id in fixtureThreads { agent.deleteThread(id) }
    return results
  }
}
#endif
