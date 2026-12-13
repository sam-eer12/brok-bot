import Network
import os
import BrokKit
import BrokHarness
import SwiftUI
import WebKit

/// What a tool reads back from a page: its outline, consent overlays cleared, and the page after an action.
extension BrowserModel {
  /// `answerOverlay` false leaves an overlay to the agent (the page after its own click, type, select
  /// or key: a dialog it just opened is not closed); the read still lists the options.
  func pageOutline(_ tab: BrowserTab, task id: String, start: Int, frame: String?, answerOverlay: Bool = true)
    async throws -> [String: Any]
  {
    try checkSiteRule(tab)
    var r = try await tab.frameOutline(start: start, frameID: frame)
    guard tasks[id] != nil else {
      throw BrokError.invalid("The task ended during this operation")
    }
    if frame == nil, answerOverlay, let cleared = try await clearConsent(r, tab: tab, task: id, start: start) {
      r = cleared
    }
    let rows = r["elements"] as? [[String: Any]] ?? []
    // The task's own tabs also get what the accessibility tree knows; the centres are dropped either way.
    if frame == nil, tab.owner == id, let tree = await PageAX.controls(tab) {
      r["elements"] = PageAX.merge(rows, tree)
    } else {
      r["elements"] = rows.map { $0.filter { $0.key != "x" && $0.key != "y" } }
    }
    // One map of the page: the controls of its visible child frames come after the page's own,
    // each with its frame and site (FrameMap). After the accessibility merge, whose tree holds the
    // top document only. A frame on a site the person or this task's assistant keeps agents off
    // is not read. A page that shows no frame reads none.
    let shownFrames = FrameMap.shownFrames(r)
    r["shown_frames"] = nil
    if frame == nil, shownFrames > 0 {
      let children = await tab.childFrameReads(shown: shownFrames) { url in
        do {
          try SiteRules.check(url.absoluteString)
          try assistantSiteCheck(url.absoluteString, taskID: id)
          return true
        } catch { return false }
      }
      guard tasks[id] != nil else { throw BrokError.invalid("The task ended during this operation") }
      r = FrameMap.merge(r, children: children)
    }
    r["tab"] = tab.id
    r["loading"] = tab.loading
    // The page's own tools, fenced as page text: only for the whole tab, and only while allowed.
    r["page_tools"] = frame == nil ? pageToolListing(r["page_tools"], tab: tab) : nil
    if r["sensitive"] as? Bool == true {
      let secure = (r["elements"] as? [[String: Any]])?.contains { $0["secure"] != nil } == true
      r["user_note"] = secure ? SecureCard.readNote : HandBack.message
    }
    // A verification check that stops the page is the person's: the read says so (needs_user,
    // captcha). An inline one leaves the rest of the page to the agent, and the read says that.
    if let check = r["challenge"] as? [String: Any] {
      if check["blocks"] as? Bool == true {
        r.merge(botCheck(VerificationCheck(host: tab.verificationHost), tab: tab.id, task: id)) { _, new in new }
      } else if (r["user_steps"] as? [String]) == ["captcha"] {
        // The inline check is the only step that is the person's: one note, not "finish now".
        r["user_note"] = VerificationCheck.inlineNote
      } else {
        r["challenge_note"] = VerificationCheck.inlineNote
      }
    }
    // An overlay's option words are the page's: fenced like any page text.
    if var consent = r["consent"] as? [String: Any], let options = consent["options"] as? [[String: Any]] {
      consent["options"] = options.map { option in
        var option = option
        option["label"] = PageFence.fence(option["label"] as? String ?? "")
        return option
      }
      r["consent"] = consent
      r["consent_note"] = "An overlay covers this page. To clear it, click the option of kind private (it shares the least). An accept choice always asks the user."
    }
    return r
  }
  /// Answers a cookie, consent, survey or newsletter overlay on the task's own page before the agent
  /// acts there. It runs on the read the agent acts from (read, and the page after open, go or back;
  /// never on a site after the agent's own click, click_point, typing, select or key there, which may
  /// have opened the dialog), not in `admitWebAction`: a press there would drop the refs of the action
  /// that asked.
  /// The choice is an ordinary gated click (`runWebAction`: decide, record, ask, press check), so the
  /// private option passes without a card only where any plain click would. With only an accept
  /// choice its card asks; Decline leaves the overlay and the run waits for the person (needs_user).
  /// Once per site and task. Returns the page after the choice, or nil when nothing was pressed.
  private func clearConsent(_ page: [String: Any], tab: BrowserTab, task id: String, start: Int) async throws
    -> [String: Any]?
  {
    guard Self.mostPrivate, tab.owner == id, tasks[id]?.finished == false, tasks[id]?.allowActions == true,
      let options = (page["consent"] as? [String: Any])?["options"] as? [[String: Any]],
      (page["challenge"] as? [String: Any])?["blocks"] as? Bool != true
    else { return nil }
    func first(_ kind: String) -> [String: Any]? { options.first { $0["kind"] as? String == kind } }
    // Only neutral choices (manage, settings): the agent decides, and an accept behind them still asks.
    guard let pick = first("private") ?? first("accept"), let ref = pick["ref"] as? String else { return nil }
    let host = tab.verificationHost
    guard tasks[id]?.consentHosts.insert(host).inserted == true else { return nil }
    let label = String((pick["label"] as? String ?? "").prefix(60))
    // Brok's own press is a step like the agent's: in the step list and in behaviour history.
    let operation = UUID()
    let context = behaviorContexts[id]
    if let context, !recordBehavior(context, .toolRequested, operationID: operation, tool: .browser("click")) { return nil }
    agentTabs.step(task: id, tool: "click", arguments: ["tab": tab.id, "ref": ref])
    do {
      _ = try await runWebAction(
        name: "click", arguments: ["tab": tab.id, "ref": ref], tab: tab, taskID: id,
        allowed: { [weak self] in self?.tasks[id] != nil })
      if let context { recordBehavior(context, .toolReturned, operationID: operation, tool: .browser("click")) }
    } catch {
      if let context { recordBehavior(context, .toolFailed, operationID: operation, tool: .browser("click")) }
      agentTabs.stepFailed(task: id, tool: "click", AgentPrivacy.redact(error.localizedDescription))
      // A declined or unanswered private choice leaves the overlay to the agent; an accept stops the run.
      let reason = (error as? BrokError)?.errorDescription
      guard pick["kind"] as? String == "accept",
        reason == ActionAdmission.declined || reason == ActionAdmission.needsPerson,
        tasks[id]?.finished == false
      else { return nil }
      let message = "The cookie banner on \(host) is the user's to answer: Brok does not accept all cookies without them."
      if agentTabs.run(for: id) != nil {
        finishTurn(id, outcome: RunRecord.Outcome.waiting.rawValue, summary: message, result: tab, source: .host)
      }
      var stopped = page
      stopped["needs_user"] = true
      stopped["user_note"] = message
      stopped["message"] = message
      return stopped
    }
    onTaskChoice?(id, "Chose '\(label)' on \(host)")
    await tab.settleAfterAction()
    guard tasks[id] != nil else { throw BrokError.invalid("The task ended during this operation") }
    return try await tab.frameOutline(start: start, frameID: nil)
  }
  /// The page after an action or a navigation, so the agent needs no extra read call. An action
  /// in a child frame returns that frame, so the main page's references stay valid.
  func pageAfter(_ tab: BrowserTab, task id: String, acting a: [String: Any] = [:], full: Bool = false)
    async throws -> [String: Any]
  {
    await tab.settleAfterAction()
    guard tasks[id] != nil else {
      throw BrokError.invalid("The task ended during this operation")
    }
    // A redirect onto a Never site was not loaded; the agent learns why instead of "not readable".
    try checkSiteRule(tab, afterAction: true)
    var frame = a["frame"] as? String
    if let ref = a["ref"] as? String, ref.hasPrefix("e"), let end = ref.firstIndex(of: "_") {
      frame = String(ref[ref.index(after: ref.startIndex)..<end])
    }
    if let f = frame, tab.frames[f]?.isMainFrame != false { frame = nil }
    // The action already happened, so a page that cannot be read yet is not a failure.
    guard var page = try? await pageOutline(tab, task: id, start: 0, frame: frame, answerOverlay: a.isEmpty) else {
      return ["tab": tab.id, "loading": tab.loading, "note": "The page is not readable yet. Use wait."]
    }
    // A short page: every action result carrying the whole text (up to 24,000 characters) made each
    // agent turn slower than the read it saved (bench, 16 jobs: 857 s against 560 s). read has the rest.
    if !full, let text = page["text"] as? String, text.count > Self.shortText {
      page["text"] = String(text.prefix(Self.shortText))
      page["next_start"] = nil
      page["text_note"] = "Shortened after the action. Use read for the full text."
    }
    return page
  }
  static let shortText = 1500
}
