import Network
import os
import BrokKit
import BrokHarness
import SwiftUI
import WebKit

// The site checks on a task: its site list and rules, web-action approval, Never sites,
// repl's fetch, and the connect proxy and redirect checks that fetch and URL watches use.
extension BrowserModel {
  /// Every task has a site list. The first site asks before it is recorded.
  /// Another site asks, and the yes is kept on this task only. An ended pass asks and then refuses.
  func sites(for taskID: String) -> [String] {
    (tasks[taskID]?.pass?.sites ?? []).sorted()
  }

  func setSites(_ hosts: [String], taskID: String) {
    guard var task = tasks[taskID] else { return }
    var pass = task.pass ?? TaskPass.begin(taskID: taskID)
    pass.replace(with: hosts)
    task.pass = pass
    tasks[taskID] = task
  }

  /// The person's rule for `address` as the door reads it for this exact call: Ask every step
  /// reads as normal once the person said yes to this call on its person_step confirm card,
  /// which only their answer grants (`personStepAnswered`, R16). The yes covers one call.
  func siteRule(_ address: String?, tool: String, arguments: [String: Any], task: String) -> SiteRule {
    let rule = SiteRules.rule(for: address)
    guard rule == .ask, let relay = RelayOrchestrator.shared,
      relay.takesConfirm(tool: tool, argsHash: PersonStep.argsHash(arguments), path: nil, task: task)
    else { return rule }
    return .normal
  }

  /// An Ask every step site asks nothing here: moving there reads, and each changing step there
  /// goes to the person's confirm card (`ApprovalDoor`, `siteRule`).
  func authorizeSite(_ raw: String, taskID: String) async throws {
    // A Never rule refuses before any card, for every task (SiteRules), and so does a site turned
    // off for the assistant whose task this is (AssistantScope).
    try SiteRules.check(raw)
    try assistantSiteCheck(raw, taskID: taskID)
    var pass = tasks[taskID]?.pass ?? TaskPass.begin(taskID: taskID)
    if pass.ended { throw BrokError.invalid(ActionAdmission.needsPerson) }
    let host = TaskPass.host(raw)
    guard !host.isEmpty else { return }
    switch TaskPass.admit(pass: &pass, site: host) {
    case .already:
      tasks[taskID]?.pass = pass
      return
    case .ask:
      // At Allow all, and in a task at Proactive, a new site takes no card.
      if taskStandsProactive(taskID) || RelayOrchestrator.shared?.level == .proactive {
        pass.allow(site: host)
        tasks[taskID]?.pass = pass
        return
      }
      let relay = relayTask(taskID, tasks[taskID]) ?? RelayOrchestrator.shared
      guard let relay else { throw BrokError.invalid(ActionAdmission.needsPerson) }
      let first = pass.sites.isEmpty
      let human = await relay.confirmAnswer(
        "Brok wants to act on \(host)",
        first
          ? "Allow this task to act on \(host). A yes covers only this task."
          : "This task did not start on this site. A yes covers only this task.",
        thread: threadID(forTask: taskID))
      guard human == .yes else {
        throw BrokError.invalid(human == .no ? ActionAdmission.declined : ActionAdmission.needsPerson)
      }
      pass.allow(site: host)
      guard !pass.needsSiteAsk(site: host) else { throw BrokError.invalid(ActionAdmission.needsPerson) }
      tasks[taskID]?.pass = pass
    }
  }

  /// Judges a page action, records the intent, and asks when the effect needs a person.
  /// `admitted` is a yes already given for that intent. A higher live effect, or a different
  /// element, still stops the action.
  /// The returned intent is checked again against the live element inside `frameAction`.
  func admitWebAction(
    name: String, arguments: [String: Any], tab: BrowserTab, taskID: String,
    admitted: ApprovalGate.ActionIntent? = nil
  ) async throws -> ApprovalGate.ActionIntent {
    // Refused before any ask: nobody is asked to approve a press in a verification check. The same
    // rule as the press (FrameBridge.frameAction): an accessibility ref counts any check shown.
    let accessibilityRef = (arguments["ref"] as? String)?.hasPrefix("x") == true
    if let check = await tab.verificationCheck(arguments, anyShown: accessibilityRef) { throw check }
    if !tab.address.isEmpty { try await authorizeSite(tab.address, taskID: taskID) }
    let live = await tab.elementFacts(name: name, arguments: arguments)
    guard live.connected else { throw BrokError.invalid(ActionAdmission.pageChanged) }
    let site = URL(string: tab.address)?.host
    let gate = ActionAdmission.action(
      name: name, arguments: arguments, site: site, pageVersion: tab.pageVersion, live: live)
    // `action` stored the classification from the live reading. Use that, then the press reads again.
    let effect = gate.effect ?? ApprovalGate.resolved(gate)
    if let admitted, admitted.elementID != gate.elementID || admitted.pageVersion != tab.pageVersion {
      throw BrokError.invalid(ActionAdmission.pageChanged)
    }
    // A yes is for one effect. Next becoming Pay is a new ask, not a press.
    let reused = admitted?.effect == effect && admitted?.passwordForm == gate.passwordForm ? admitted : nil
    let relay = relayTask(taskID, tasks[taskID])
    // No relay means ask. A task's click switch is not Autopilot.
    let scheduled = isUnattended(task: taskID)
    // With nobody watching, reading, and a plain click or key move on a site the person's own
    // words name, follow their ask level; every other step asks on a deferred card. The site is
    // the one the step lands in: another site's frame inside the tab is that site. A key on a
    // field, list, slider or switch changes a value, so it is not a key move.
    let moves = name != "key" || UnattendedAuthority.keyMoves(on: live.reading)
    let covered: Bool = moves && relay?.wordsCover(effect, site: tab.actionSite(arguments)) == true
    // The site rule only raises: Ask every step parks a change on person_step until the
    // person's yes covers this exact call.
    let rule = siteRule(tab.address, tool: name, arguments: arguments, task: taskID)
    let request = ApprovalDoor.Request(
      .action(gate), standing(task: taskID, else: RelayOrchestrator.standing(relay, present: !scheduled)), site: rule,
      taskID: taskID)
    let readback = ActionAdmission.readback(effect: effect, label: gate.label ?? live.label, reading: live.reading)
    // The person's secure card submit answers the one sign-in or pay press after it, on the same
    // page (SecureCard.Pass); the door journals the step when it runs. Any other step leaves it.
    var passed = false
    if let pass = tasks[taskID]?.securePasses[tab.id] {
      let pressed = arguments["ref"] as? String
      var inForm = false
      if let field = pass.field, let pressed { inForm = await tab.sharesForm(field, pressed, arguments: arguments) }
      passed = reused == nil && StepJournal.live?.stuck == nil
        && pass.covers(effect: effect, tool: name, key: arguments["key"] as? String, tab: tab.id,
                       pageVersion: tab.pageVersion, amount: readback.amount, ref: pressed, inForm: inForm)
      if passed || pass.usedUp(effect: effect, tool: name, key: arguments["key"] as? String, inForm: inForm) {
        tasks[taskID]?.securePasses[tab.id] = nil
      }
    }
    // A pay press the page does not let Brok read may pay. A send or delete it cannot read
    // follows the level like any other step.
    let pays: ApprovalDoor.PaySense =
      effect != .pay ? .no : readback.readable ? .yes(amount: readback.amount) : .unreadable
    let doorAnswer = ApprovalDoor.answer(request, facts: .init(
      secureField: !gate.passwordForm.isEmpty && !passed && reused == nil, botCheck: false,
      pays: pays, covered: passed || reused != nil, path: nil,
      hostKeyChanged: nil, runsAnything: false, ref: arguments["ref"] as? String ?? ""))
    // Paying shows no approval card: the person's submit on the secure card is the yes.
    if case .blocked(.pay) = doorAnswer { throw BrokError.invalid(SecureCard.payOnCard) }
    var decision = try doorAnswer.decision()
    // The secure card's submit is the yes on a card the door showed: the journal writes it down first.
    if passed, decision == .ask, let live = StepJournal.live, !live.allowed() {
      throw BrokError.invalid("The step was not run because the task's step record could not be saved.")
    }
    // A standing yes for routine steps here (this task, or always on the site) answers instead of
    // a card; it never covers a hard stop, a scheduled run or a site set to ask or Never, and it
    // stands only in a turn the person started (`standingYesStands`), or for a step the person's
    // words cover in a run nobody watches: never for a link, a light ask, a paired app, a
    // hand-off or anything else a schedule or check-in does.
    // Grants are kept by the site as its rules name it (“shop.example.com”, without www).
    let grantSite = SiteRules.site(tab.address)
    let standing: Bool = !scheduled && standingYesStands(task: taskID)
    if standing || covered,
      RoutineGrants.covers(decision: decision, effect: effect, site: grantSite, rule: rule, scheduled: scheduled,
                           covered: covered, taskSites: tasks[taskID]?.routineSites ?? [], alwaysSites: RoutineGrants.sites())
    {
      decision = .auto
    }
    let intent = reused ?? ApprovalGate.record(gate, effect: effect, mint: { UUID().uuidString })
    if reused == nil, let pending = tasks[taskID]?.pendingApprovals {
      tasks[taskID]?.pendingApprovals = ApprovalGate.mergePending(pending, intent)
    }
    try SiteRules.check(tab.address)
    let answer: ApprovalGate.HumanAnswer
    if decision == .auto || reused != nil || passed {
      answer = .yes
    } else {
      let askRelay = relay ?? RelayOrchestrator.shared
      guard let askRelay else { throw BrokError.invalid(ActionAdmission.needsPerson) }
      if live.reading.consent == "accept" {
        // An overlay's accept choice is named for what it does. Decline leaves the overlay.
        // A raised effect (a price, "Accept & pay") keeps its own line: the card states what it approves.
        let detail = "This agrees to everything the banner asks, including sharing with the site’s partners. Decline leaves the banner as it is."
        answer = await askRelay.confirmAnswer(
          "Accept all cookies on \(site ?? "this site")?",
          effect == .access ? detail : detail + "\n" + readback.summary,
          button: "Accept all", thread: threadID(forTask: taskID), site: site)
      } else if live.reading.consent == "private" {
        // The private choice is named too. It asks only where a plain click asks, or where a guard
        // (price, card, form) raised it; then the card carries the gate's own effect line.
        let choice = (gate.label ?? live.label).prefix(60)
        answer = await askRelay.confirmAnswer(
          "Choose '\(choice)' on \(site ?? "this site")?",
          effect == .click
            ? "This answers the site’s banner with the option that shares the least. Decline leaves the banner as it is."
            : readback.summary,
          button: "Choose", thread: threadID(forTask: taskID), site: site)
      } else {
        let title = "Brok wants to \(name) on this page"
        // A routine step may be allowed for the rest of the task, or always on this site.
        var offer: RelayOrchestrator.Approval.GrantOffer?
        if let grantSite, RoutineGrants.qualifies(effect), standing, rule == .normal {
          offer = .init(site: grantSite, forTask: { [weak self] in self?.tasks[taskID]?.routineSites.insert(grantSite) },
                        always: { RoutineGrants.allow(grantSite) })
        }
        answer = await askRelay.confirmAnswer(title, readback.summary, thread: threadID(forTask: taskID), site: site,
                                              effect: effect, grants: offer)
      }
    }
    // A yes given before the site became Never does not press (the rule is read again).
    try checkSiteRule(tab)
    guard ApprovalGate.beforeInput(
      intent: intent, answer: answer, liveElement: live.bind, liveVersion: tab.pageVersion, liveEffect: effect)
    else {
      throw BrokError.invalid(ActionAdmission.blocked(
        answer: answer, decision: decision, effectChanged: effect != intent.effect))
    }
    tab.noteApprovedElement(try? tab.actionFrame(arguments))
    return intent
  }

  /// Refuses a tab on a site the person set to Never, and reports a load the tab refused for it.
  /// `afterAction` (only `pageAfter`): the action ran before the refused load, so it says so.
  func checkSiteRule(_ tab: BrowserTab, afterAction: Bool = false) throws {
    if let blocked = tab.ruleBlocked {
      tab.ruleBlocked = nil
      let assistant = tab.ruleBlockedByAssistant ? (tab.owner.flatMap { assistantScope(forTask: $0)?.profile.name } ?? "This assistant") : nil
      throw SiteRuleRefusal(site: SiteRules.site(blocked) ?? blocked, redirect: afterAction, assistant: assistant)
    }
    try SiteRules.check(tab.address)
    // An agent tab's owner is its task: that assistant's own Never sites apply too.
    if let owner = tab.owner { try assistantSiteCheck(tab.address, taskID: owner) }
  }
  /// repl's fetch: an address read without a page. GET only, the same address checks as go (each
  /// redirect too), and only in tasks without the user's sign-ins: a raw page can carry tokens that
  /// a read never shows. The body is redacted before it is cut.
  func fetch(_ address: String, task: BrowserTask) async throws -> [String: Any] {
    guard task.isolated else {
      throw BrokError.invalid("fetch works only in tasks without the user's sign-ins. Open the page and read it.")
    }
    let url = try BrowserPolicy.url(address)
    try Self.check(url, task)
    try assistantSiteCheck(url.absoluteString, taskID: task.capability.task)
    // ponytail: no cookies (an isolated task has no sign-ins); send the task store's if sites need them.
    let configuration = URLSessionConfiguration.ephemeral
    // Through a connect proxy when one is set (the verification harness sets one), else direct.
    if let endpoint = ConnectProxy.endpoint() {
      configuration.connectionProxyDictionary = [
        kCFNetworkProxiesHTTPEnable as String: 1,
        kCFNetworkProxiesHTTPProxy as String: endpoint.host,
        kCFNetworkProxiesHTTPPort as String: endpoint.port,
        kCFNetworkProxiesHTTPSEnable as String: 1,
        kCFNetworkProxiesHTTPSProxy as String: endpoint.host,
        kCFNetworkProxiesHTTPSPort as String: endpoint.port,
      ]
    }
    let session = URLSession(configuration: configuration, delegate: FetchRedirects(task.allows), delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }
    let (bytes, response) = try await session.bytes(for: URLRequest(url: url, timeoutInterval: 10))
    try SiteRules.check(response.url?.absoluteString)
    let http = response as? HTTPURLResponse, type = http?.mimeType ?? ""
    guard type.isEmpty || type.hasPrefix("text/") || ["json", "xml", "javascript"].contains(where: type.contains) else {
      return ["url": response.url?.absoluteString ?? address, "status": http?.statusCode ?? 0, "type": type, "body": "",
        "note": "Not text. Open the address in a tab instead."]
    }
    var data = Data()
    for try await byte in bytes {
      data.append(byte)
      if data.count >= 2_000_000 { break }
    }
    let body = AgentPrivacy.redact(String(decoding: data, as: UTF8.self))
    // The body stays inside the program; only what it logs reaches the model (Repl's output cap).
    return ["url": response.url?.absoluteString ?? address, "status": http?.statusCode ?? 0, "type": type,
      "body": body, "cut": data.count >= 2_000_000]
  }
  static func check(_ url: URL, _ task: BrowserTask) throws {
    try SiteRules.check(url.absoluteString)
    if let allows = task.allows, !allows(url) {
      throw BrokError.invalid(
        "This agent may not open \(url.host ?? "this address"). The user sets its sites in Brok › Settings › Engines & models.")
    }
  }
}

/// A connect proxy published as `BROK_CONNECT_PROXY` (`host:port`), which the verification
/// harness sets. Agent tabs and fetch use it when set and dial out directly when not. User tabs
/// never do.
enum ConnectProxy {
  static let envName = "BROK_CONNECT_PROXY"

  static func endpoint() -> (host: String, port: Int)? {
    guard let raw = ProcessInfo.processInfo.environment[envName] else { return nil }
    let parts = raw.split(separator: ":", maxSplits: 1).map(String.init)
    guard parts.count == 2, let port = Int(parts[1]), (1...65535).contains(port), !parts[0].isEmpty else {
      return nil
    }
    return (parts[0], port)
  }

  static func webKitConfiguration() -> ProxyConfiguration? {
    guard let endpoint = endpoint(), let port = NWEndpoint.Port(rawValue: UInt16(endpoint.port)) else { return nil }
    return ProxyConfiguration(httpCONNECTProxy: NWEndpoint.hostPort(host: NWEndpoint.Host(endpoint.host), port: port))
  }
}

/// Each redirect of a repl fetch or a URL watch passes the same checks as the first address.
final class FetchRedirects: NSObject, URLSessionTaskDelegate, Sendable {
  let allows: (@Sendable (URL) -> Bool)?
  init(_ allows: (@Sendable (URL) -> Bool)?) { self.allows = allows }
  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest) async -> URLRequest?
  {
    guard let url = request.url, (try? BrowserPolicy.url(url.absoluteString)) != nil, allows?(url) ?? true, SiteRules.rule(for: url.absoluteString) != .never else { return nil }
    return request
  }
}
