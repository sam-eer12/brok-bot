import AppKit
import Combine
import CoreGraphics
import BrokKit

/// Questions (ask_user), approval cards and their answers, and the one-time consent card.
extension RelayOrchestrator {
  // MARK: questions (ask_user)

  /// Puts a form in the panel and waits; nil when nobody answered within the timeout. When the
  /// panel is hidden, a notification brings it up.
  func ask(_ title: String, _ questions: [RelayQuestion]) async -> [String: String]? {
    // Inside a socket call the form closes before the caller stops waiting (SocketCall): an
    // answer after that would reach nobody.
    let life: TimeInterval
    if let call = SocketCall.live {
      guard let left = call.cardWindow().cardLife(RelayAsk.timeout, now: Date()) else { return nil }
      life = left
    } else {
      life = RelayAsk.timeout
    }
    return await withCheckedContinuation { continuation in
      Task { @MainActor in
        var settled = false
        // A closure literal keeps the task's main-actor isolation; a local func would not.
        let finish = { [weak self] (answers: [String: String]?) in
          guard let self, !settled else { return }
          settled = true
          continuation.resume(returning: answers)
          self.objectWillChange.send()
          self.questionForms.removeAll { $0.title == title && $0.questions == questions }
        }
        let form = QuestionForm(
          title: title, questions: questions, after: self.transcript.last(where: { $0.role == "you" })?.id,
          threadID: self.threadID
        ) { answers in
          finish(answers)
        }
        questionForms.append(form)
        // Wherever the user is, as an approval is: inline, the bar, the slim line, or only a
        // notification over a full-screen app.
        let placement = answerPlacement()
        if placement == .notificationOnly || placement == .alert { deferred.insert(form.id) }
        if placement.showsBar { showForAnswer() }
        if placement.notifies || placement == .alert { notifyAsks(form) }
        Task { [weak self] in
          try? await Task.sleep(nanoseconds: UInt64(life * 1_000_000_000))
          guard let self else { return }
          self.finishForm(form)
        }
      }
    }
  }
  /// The timeout side of ask(): called on the main actor after the wait.
  fileprivate func finishForm(_ form: QuestionForm) {
    form.answer([:])
  }
  /// “Brok asks”, once per question, while the user is in another app.
  private func notifyAsks(_ form: QuestionForm) {
    guard Self.persists, !NSApp.isActive, notifiedCards.insert(form.id).inserted else { return }
    TaskNotifications.shared.post(threadID: threadID, title: "Brok asks", body: form.title, always: true, kind: .ask)
  }
  /// “Brok needs your OK” for the one-time card, once while it waits, out of view.
  private func notifyConsent(thread: String?) {
    guard Self.persists, !NSApp.isActive, consentWaiting, !consentNotified else { return }
    consentNotified = true
    TaskNotifications.shared.post(threadID: thread ?? threadID, title: "Brok needs your OK", body: ApprovalLevel.consentTitle,
                                  asks: true, kind: .ask)
  }
  /// The panel handed the answers in; the chat keeps them as the person's reply.
  func answer(_ form: QuestionForm, _ answers: [String: String]) {
    questionForms.removeAll { $0.id == form.id }
    deferred.remove(form.id)
    let kept = AnsweredQuestion(id: form.id, items: Self.answeredItems(form.questions, answers), at: Date(),
                                threadID: form.threadID, after: form.after)
    answeredQuestions = Array((answeredQuestions + [kept]).suffix(30))
    form.answer(answers)
  }
  /// Each question with its answer as the chip shows it: a choice's title, the columns as given.
  nonisolated static func answeredItems(_ questions: [RelayQuestion], _ answers: [String: String]) -> [AnsweredQuestion.Item] {
    questions.map { question in
      let text = answers[question.id]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      let shown = text.isEmpty ? nil : (question.columns == nil ? RelayAsk.split(text).title : text)
      return AnsweredQuestion.Item(question: question.label, answer: shown, choices: question.choices)
    }
  }
  /// A chip's answer changed after Brok moved on: the turn already has the old one, so the new
  /// one goes as the person's next message, and the chip shows it.
  func changeAnswer(_ answered: AnsweredQuestion, at index: Int, to value: String) {
    let words = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard answered.items.indices.contains(index), !words.isEmpty, words != answered.items[index].answer,
          let at = answeredQuestions.firstIndex(where: { $0.id == answered.id }) else { return }
    let item = answered.items[index]
    guard ask("Change my answer to \u{201C}\(item.question)\u{201D}: \(words)") else { return }
    var items = answered.items
    items[index] = AnsweredQuestion.Item(question: item.question, answer: RelayAsk.split(words).title, choices: item.choices)
    var updated = answeredQuestions
    updated[at] = AnsweredQuestion(id: answered.id, items: items, at: answered.at, threadID: answered.threadID, after: answered.after)
    answeredQuestions = updated
  }
  /// The one waiting question the window's composer answers (RelayAsk.composerAnswers), if any.
  var composerQuestion: QuestionForm? {
    guard questionForms.count == 1, let form = questionForms.first, RelayAsk.composerAnswers(form.questions) else { return nil }
    return form
  }
  /// Words sent from the composer while one question waits answer it, as the person's reply.
  func answerFromComposer(_ text: String) -> Bool {
    guard let form = composerQuestion, let question = form.questions.first else { return false }
    answer(form, [question.id: text])
    return true
  }
  /// What a message box does with the words sent from it (`MessagePlan`): the window's composer,
  /// the dock and the bar all ask here before anything leaves. `answersQuestion` is off for the
  /// bar: its words are always a new message, and a waiting question has its own card under it.
  func messagePlan(_ typed: String, hasAttachments: Bool, answersQuestion: Bool = true) -> MessagePlan {
    MessagePlan.of(
      typed, hasAttachments: hasAttachments, shortcuts: ShortcutBook.shared.shortcuts,
      mentionRefusal: mentionRefusal(typed, hasAttachments: hasAttachments), questionWaits: answersQuestion && composerQuestion != nil)
  }

  // MARK: approvals

  /// Asks the user, wherever they are (`ApprovalPlacement`): inline in Brok's chat while it is
  /// on screen; in the ⌥Space bar while it is up; in the chat with the slim line while Brok's
  /// window is in front; else in the bar without taking the keyboard, with a notification (only
  /// the notification over a full-screen app). The alert is the last resort, when no screen can
  /// show the bar. `thread` is the asking run's thread; `app` names the Mac app a script reaches,
  /// for the Automation line; `more` is the exact script (or a plugin's arguments, `moreName`
  /// “the details”), shown on request, or open with `moreOpen` (a page tool's exact arguments);
  /// `picture` is a screenshot with the spot marked (click_point), shown on the card or the alert.
  /// Nothing switches the main view by itself.
  /// Returns the person's HumanAnswer. A card that times out is removed and returns .timeout,
  /// which callers treat as needing a person: nothing runs.
  /// Inside a tool call the journal hears a yes before the step runs (StepJournal.Live): the
  /// step is written down first, and a yes that cannot be written down is no answer. A step
  /// that asks because its earlier outcome is unknown says so on its card.
  func confirmAnswer(_ title: String, _ detail: String, button: String = "Allow", decline: String = "Decline",
                     thread: String?, more: String? = nil, moreName: String = "the script", app: String? = nil,
                     site: String? = nil, moreOpen: Bool = false, picture: NSImage? = nil,
                     effect: ApprovalGate.Effect? = nil, proposal: TeamProposalDraft? = nil,
                     grants: Approval.GrantOffer? = nil,
                     routine: Bool = false, aboutBrok: Bool = false) async -> ApprovalGate.HumanAnswer {
    let live = StepJournal.live
    let human = await cardAnswer(
      title, live?.stuck == nil ? detail : detail + " " + StepJournal.unknownLine, button: button, decline: decline,
      thread: thread, more: more, moreName: moreName, app: app, site: site, moreOpen: moreOpen, picture: picture,
      effect: effect, proposal: proposal, grants: grants, routine: routine, aboutBrok: aboutBrok)
    if human == .yes, let live, !live.allowed() { return .error }
    return human
  }
  private func cardAnswer(_ title: String, _ detail: String, button: String, decline: String,
                          thread: String?, more: String?, moreName: String, app: String?,
                          site: String?, moreOpen: Bool, picture: NSImage?,
                          effect: ApprovalGate.Effect?, proposal: TeamProposalDraft?,
                          grants: Approval.GrantOffer?,
                          routine: Bool, aboutBrok: Bool) async -> ApprovalGate.HumanAnswer {
    #if DEBUG
    if let confirmOverride {
      return ActionAdmission.AskTimeout.settle(answered: confirmOverride(title, detail), timedOut: false)
    }
    #endif
    let exact = RelayDeferred.Action(
      title: title, detail: detail, more: more, app: app, site: site, effect: effect?.rawValue, thread: thread ?? threadID)
    if RelayDeferred.consume(exact, from: &oneTimeGrants, now: Date()) {
      note("Allowed earlier on its card: \(title)", .allowed)
      return .yes
    }
    // The person declined this exact step since their last message: the run does not ask again.
    if refusesRetry(title: title, detail: detail, thread: thread) { return .no }
    // A run nobody watches does not wait on a card: the card stays, the step does not run now,
    // and Allow queues this exact step again in the same chat.
    if activeScheduled != nil || checkingIn, exact.thread == (ownerRun?.thread ?? threadID), proposal == nil,
      grants == nil
    {
      let owner: String? = activeScheduled.map(\.profileID)
        ?? (team.activeID == team.mainProfileID ? nil : team.activeID)
      deferAsk(exact, owner: owner, button: button, decline: decline, moreName: moreName,
               moreOpen: moreOpen, picture: picture, effect: effect)
      return .timeout
    }
    // The run that asks, taken before any wait: its card is noted in its own turn only.
    let asker = thread.flatMap { agent.hub.run(for: $0) }
    let automation = await automationState(app)
    let placement = answerPlacement()
    if placement == .alert {
      let human = await alertAnswer(title: title, detail: detail, button: button, decline: decline, more: more,
                                    app: app, automation: automation.state, live: automation.live, thread: thread,
                                    picture: picture)
      record(title: title, human: human, thread: thread, asker: asker, button: button)
      return human
    }
    // Inside a socket call the card closes before the caller stops waiting (SocketCall).
    let call = SocketCall.live
    let life: TimeInterval
    if let call {
      guard let left = call.life(RelayAsk.timeout) else { return .timeout }
      life = left
    } else {
      life = RelayAsk.timeout
    }
    final class Once { var done = false }
    let once = Once()
    return await withCheckedContinuation { c in
      let id = UUID()
      let approval = Approval(id: id, title: title, detail: detail, button: button, decline: decline, threadID: thread,
                              more: more, moreName: moreName, moreOpen: moreOpen, app: app, site: site,
                              automation: automation.state,
                              automationLive: automation.live, picture: picture, effect: effect,
                              proposal: proposal, grants: grants, routine: routine, aboutBrok: aboutBrok) { [weak self] given in
        guard !once.done else { return }
        once.done = true
        let human = call?.settle(given) ?? given
        if human != given { ApprovalEnds.shared.end(id, .unanswered) }
        c.resume(returning: human)
        guard let self else { return }
        self.approvals.removeAll { $0.id == id }
        self.deferred.remove(id)
        self.record(title: title, human: human, thread: thread, asker: asker, id: id, button: button)
      }
      approvals.append(approval)
      place(approval, placement)
      Task { @MainActor [weak self] in
        try? await Task.sleep(nanoseconds: UInt64(life * 1_000_000_000))
        guard !once.done else { return }
        once.done = true
        if let call {
          call.closedUnanswered()
          ApprovalEnds.shared.end(id, .unanswered)
        }
        self?.approvals.removeAll { $0.id == id }
        self?.deferred.remove(id)
        self?.record(title: title, human: .timeout, thread: thread, asker: asker, id: id, button: button)
        c.resume(returning: ActionAdmission.AskTimeout.settle(answered: nil, timedOut: true))
      }
    }
  }
  /// A person step's card (PersonStep) in the task's chat. It holds no call: `answered` gets the
  /// person's yes or no later, and `expired` when the day sweep closed it unanswered (R26).
  func personCard(_ id: UUID, _ title: String, _ detail: String, button: String, thread: String?,
                  answered: @escaping (_ yes: Bool, _ expired: Bool) -> Void) {
    final class Once { var done = false }
    let once = Once()
    let askedAt = Date()
    let approval = Approval(id: id, title: title, detail: detail, button: button, threadID: thread,
                            personStep: true) { [weak self] human in
      guard !once.done else { return }
      once.done = true
      self?.approvals.removeAll { $0.id == id }
      self?.deferred.remove(id)
      answered(human == .yes, human != .yes && Date().timeIntervalSince(askedAt) >= RelayApproval.declineAfter)
    }
    approvals.append(approval)
    markBackground(id)
    place(approval, answerPlacement())
  }
  /// R16: the person's yes on a confirm card covers that exact call once, for a day. Only the
  /// card's answer writes it (`BrowserModel.personStepAnswered`).
  static func confirmAction(tool: String, argsHash: String, path: String?, task: String) -> RelayDeferred.Action {
    RelayDeferred.Action(title: tool, detail: argsHash, more: path ?? "", app: "", site: "", effect: "confirm", thread: task)
  }
  func grantConfirm(tool: String, argsHash: String, path: String?, task: String) {
    oneTimeGrants.append(RelayDeferred.Grant(
      action: Self.confirmAction(tool: tool, argsHash: argsHash, path: path, task: task), at: Date()))
  }
  func takesConfirm(tool: String, argsHash: String, path: String?, task: String) -> Bool {
    RelayDeferred.consume(Self.confirmAction(tool: tool, argsHash: argsHash, path: path, task: task),
                          from: &oneTimeGrants, now: Date())
  }
  /// A deferred card (RelayDeferred): its `proposal` row holds the exact step until the person
  /// answers; the card is the one every ask uses.
  private func deferAsk(_ action: RelayDeferred.Action, owner: String?, button: String, decline: String,
                        moreName: String, moreOpen: Bool, picture: NSImage?, effect: ApprovalGate.Effect?) {
    let id = UUID()
    let ask = RelayDeferred.Ask(action: action, owner: owner, askedAt: Date())
    let key = RelayDeferred.key(id)
    let rowOwner: String = owner ?? QueuedRun.personsOwn
    if let work, let payload = ask.payload() {
      work.post { ledger in _ = try ledger.enqueue(.proposal, owner: rowOwner, dedupeKey: key, payload: payload) }
    }
    let approval = deferredCard(ask, id: id, key: key, button: button, decline: decline, moreName: moreName,
                                moreOpen: moreOpen, picture: picture, effect: effect)
    place(approval, answerPlacement())
    note("Asked you on a card, so the run went on without it: \(action.title)", .auto)
  }
  /// A deferred card the last launch left, from its `proposal` row (`restoreWork`): the same card,
  /// still waiting for Allow, timed from when it was first asked. It waits in the chat, put off,
  /// as a card that lost its place does; the screenshot it may have had is not kept.
  func restoreDeferred(_ ask: RelayDeferred.Ask, key: String) {
    let approval = deferredCard(
      ask, id: UUID(), key: key, moreName: ask.action.app == nil ? "the details" : "the script",
      effect: ask.action.effect.flatMap { ApprovalGate.Effect(rawValue: $0) })
    deferred.insert(approval.id)
  }
  /// Shows a deferred ask's card: a background card, so the person's next message leaves it, and
  /// the day sweep reminds and declines it (`sweepApprovals`). Its answer closes the row.
  private func deferredCard(_ ask: RelayDeferred.Ask, id: UUID, key: String, button: String = "Allow",
                            decline: String = "Decline", moreName: String, moreOpen: Bool = false,
                            picture: NSImage? = nil, effect: ApprovalGate.Effect?) -> Approval {
    final class Once { var done = false }
    let once = Once()
    let action = ask.action
    let approval = Approval(id: id, title: action.title, detail: action.detail, button: button, decline: decline,
                            threadID: action.thread, more: action.more, moreName: moreName, moreOpen: moreOpen,
                            app: action.app, site: action.site, picture: picture, askedAt: ask.askedAt,
                            effect: effect) { [weak self] human in
      guard !once.done, let self else { return }
      once.done = true
      self.approvals.removeAll { $0.id == id }
      self.deferred.remove(id)
      self.answerDeferred(ask, key: key, yes: human == .yes)
    }
    approvals.append(approval)
    markBackground(id)
    return approval
  }
  /// The answer to a deferred card: its row closes; a yes grants that exact step once, for a day,
  /// and queues a turn in the same chat to take it.
  private func answerDeferred(_ ask: RelayDeferred.Ask, key: String, yes: Bool) {
    let rowOwner: String = ask.owner ?? QueuedRun.personsOwn
    if let work, let payload = ask.payload() {
      work.post { ledger in
        let row = try ledger.enqueue(.proposal, owner: rowOwner, dedupeKey: key, payload: payload).row
        if yes {
          if try ledger.move(row.id, .start) { _ = try ledger.move(row.id, .finish, note: "Allowed") }
        } else {
          _ = try ledger.move(row.id, .drop, note: "Declined")
        }
      }
    }
    guard yes else { return }
    let now = Date()
    guard now.timeIntervalSince(ask.askedAt) < RelayDeferred.lifetime else { return }
    oneTimeGrants.append(RelayDeferred.Grant(action: ask.action, at: now))
    let reminder = RelayReminder(
      id: RelayDeferred.resumePrefix + UUID().uuidString, text: RelayDeferred.resumeText(ask.action), due: now,
      action: true)
    queueWork(ScheduledTurn(reminder: reminder, initiator: .scheduled, profileID: ask.owner), kind: .schedule,
              key: key + ":resume")
  }
  /// Puts a new card where `placement` says: the bar (without the keyboard), a notification, or
  /// only the chat (the slim line says so while the window is in front, and announces it).
  private func place(_ approval: Approval, _ placement: ApprovalPlacement) {
    if placement == .notificationOnly { deferred.insert(approval.id) }
    if placement.showsBar { showForAnswer() }
    if placement.notifies, Self.persists, !NSApp.isActive, notifiedCards.insert(approval.id).inserted {
      TaskNotifications.shared.post(threadID: approval.threadID ?? threadID, title: "Brok needs your OK", body: approval.title,
                                    asks: approval.threadID == nil || approval.threadID == threadID, kind: .ask)
    }
  }
  /// The fallback when no screen shows Brok's chat: an alert with the card's words, its
  /// primary and Decline. When macOS itself says the app is denied, the step cannot run: the
  /// alert offers Open System Settings instead, and the step counts as declined.
  private func alertAnswer(title: String, detail: String, button: String, decline: String, more: String?,
                           app: String?, automation: AutomationState?, live: Bool,
                           thread: String?, picture: NSImage? = nil) async -> ApprovalGate.HumanAnswer {
    #if DEBUG
    if let alertOverride { return alertOverride(title) ? .yes : .no }
    #endif
    let alert = NSAlert()
    alert.messageText = title
    let line = app.flatMap { ApprovalCopy.automation(automation, app: $0, live: live) }
    let blocked = automation == .denied && live
    // A task takes many steps: its alert promises only that task, not “this one step”.
    let suffix = blocked ? ApprovalCopy.alertDenied(app: app ?? "the app")
      : button == "Start" ? ApprovalCopy.startAlertSuffix
      : button == "Send" ? ApprovalCopy.sendAlertSuffix : ApprovalCopy.alertSuffix
    alert.informativeText = ([detail, line].compactMap { $0 }).joined(separator: "\n\n") + "\n\n" + suffix
    // The script (or the details) scrolls in a box of its own, so the buttons stay on screen. A
    // marked screenshot is the question itself, so it takes the place.
    if let picture { alert.accessoryView = Self.pictureBox(picture) } else if let more { alert.accessoryView = Self.moreBox(more) }
    NSApp.activate(ignoringOtherApps: true)
    if blocked {
      let human = await MacApproval.ask(alert, button: "Open System Settings", decline: "Decline", thread: thread)
      if human == .yes { openAutomationSettings(for: app) }
      return human == .timeout ? .timeout : .no
    }
    return await MacApproval.ask(alert, button: button, decline: decline, thread: thread)
  }
  /// Cards that lost their place (the column went, the window closed or went to the Dock): while
  /// Brok's window is in front, the slim line says they wait; out of view, the bar shows them
  /// without taking the keyboard (only a notification over a full-screen app). Cards the user put
  /// off (Later, or the bar put away) wait in the chat. Only when no screen can show the bar do
  /// they move to the alert, one by one, each still answering the run that asked.
  func reviewHiddenCards() {
    guard !movingCards else { return }
    let waiting = approvals.filter { !deferred.contains($0.id) }
    let forms = questionForms.filter { !deferred.contains($0.id) }
    let consent = consentWaiting && !consentDeferred
    guard !waiting.isEmpty || !forms.isEmpty || consent, !chatShown(), !panelVisible(), !windowKey() else { return }
    if screenAvailable() {
      // As a new card would be placed: the bar with a notification, or over a full-screen app
      // only the notification (each says so once).
      let placement: ApprovalPlacement = frontFullScreen() ? .notificationOnly : .bar
      for card in waiting { place(card, placement) }
      for form in forms {
        if placement == .notificationOnly { deferred.insert(form.id) }
        notifyAsks(form)
      }
      if consent {
        if placement == .notificationOnly { consentDeferred = true }
        notifyConsent(thread: nil)
      }
      if placement.showsBar, waiting.isEmpty { showForAnswer() }
      return
    }
    movingCards = true
    Task { @MainActor in
      defer { movingCards = false }
      while let card = approvals.first, !chatShown(), !panelVisible(), !screenAvailable() {
        approvals.removeAll { $0.id == card.id }
        let human = await alertAnswer(title: card.title, detail: card.detail, button: card.button, decline: card.decline,
                                      more: card.more, app: card.app, automation: card.automation,
                                      live: card.automationLive, thread: card.threadID, picture: card.picture)
        if human == .no { decline(card) } else { card.answer(human) }
      }
    }
  }

  /// The app went to the background with cards waiting in Brok's chat: a notification says
  /// so, once per card. Nothing comes forward by itself.
  func cardsWaitUnseen() {
    guard Self.persists, !panelVisible() else { return }
    // Questions and the one-time card say so too, each once.
    for form in questionForms { notifyAsks(form) }
    notifyConsent(thread: nil)
    let fresh = approvals.filter { notifiedCards.insert($0.id).inserted }
    guard let first = fresh.first else { return }
    // Brok's own step may ask macOS on first use; a task's step waits for the in-context card.
    TaskNotifications.shared.post(threadID: first.threadID ?? threadID, title: "Brok needs your OK", body: first.title,
                                  asks: first.threadID == nil || first.threadID == threadID, kind: .ask)
  }

  /// A script or a tool's arguments in an alert: a fixed-height box that scrolls.
  private static func moreBox(_ text: String) -> NSView {
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 420, height: 140))
    let view = NSTextView(frame: scroll.bounds)
    view.string = text
    view.isEditable = false
    view.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
    view.autoresizingMask = [.width]
    scroll.documentView = view
    scroll.hasVerticalScroller = true
    scroll.borderType = .bezelBorder
    return scroll
  }
  private static func pictureBox(_ picture: NSImage) -> NSView {
    let width = min(420, picture.size.width)
    let height = picture.size.width > 0 ? width * picture.size.height / picture.size.width : 0
    let view = NSImageView(frame: NSRect(x: 0, y: 0, width: width, height: height))
    view.image = picture
    view.imageScaling = .scaleProportionallyUpOrDown
    view.setAccessibilityLabel(PointClick.pictureLabel)
    return view
  }
  /// The collapsed card after an answer. A task's card and its answer also join the turn of the
  /// run that asked (`asker`), while that run is still going, in its record (the session log). A
  /// card left over from a stopped run is not written into a later one, and Brok's own chats,
  /// which show their answered cards themselves, are never written to.
  private func record(title: String, human: ApprovalGate.HumanAnswer, thread: String?, asker: AgentRun?,
                      id: UUID = UUID(), button: String) {
    let allowed = human == .yes
    if let asker, let thread, asker.isActive, !asker.spec.relay, !agent.isBrokChatID(thread) {
      asker.noteCard(title, human)
    }
    // Only the user's Allow on a step counts; Start, Work here, automatic approvals and
    // declined/cancelled cards cannot trigger the approval-level hint.
    if allowed, button == "Allow" { HintCenter.shared.recordAllowedStep() }
    answered.append(AnsweredApproval(id: id, title: title, allowed: allowed, at: Date(), threadID: thread,
                                     byVoice: voiceAnswering == id))
    if answered.count > 20 { answered.removeFirst(answered.count - 20) }
  }

  /// A spoken answer in a call (RelayController.answerByVoice): the card's own `answer`, exactly
  /// as its button gives it, never a new approval. A yes counts only for a voice-eligible effect
  /// with voice answers on; anything but yes or no is ignored. False when nothing was answered.
  @discardableResult func answerByVoice(_ id: UUID, _ human: ApprovalGate.HumanAnswer) -> Bool {
    guard human == .yes || human == .no, let card = approvals.first(where: { $0.id == id }) else { return false }
    if human == .yes {
      // Never where the card's own Allow is hidden (macOS denies the app's Automation right now).
      guard CallVoice.allowable(card.effect, enabled: RelayController.voiceAnswers),
        !(card.automation == .denied && card.automationLive)
      else { return false }
    }
    voiceAnswering = id
    if human == .no { decline(card) } else { card.answer(human) }
    voiceAnswering = nil
    return true
  }

  /// macOS Automation permission for a script's app, read off the main thread. `live` is false
  /// when macOS could not say (the app is closed) and the state is only what was remembered.
  private func automationState(_ app: String?) async -> (state: AutomationState?, live: Bool) {
    guard let app, let bundleID = ApprovalCopy.bundleID(for: app) else { return (nil, false) }
    if let state = await Task.detached(priority: .userInitiated, operation: {
      MacAccess.automationState(bundleID: bundleID)
    }).value {
      automationKnown[bundleID] = state
      return (state, true)
    }
    return (automationKnown[bundleID], false)
  }
  /// What a script run showed about the app's Automation permission: it ran (allowed), or
  /// macOS refused it (denied, -1743).
  func learnAutomation(app: String?, _ state: AutomationState) {
    guard let app, let bundleID = ApprovalCopy.bundleID(for: app) else { return }
    automationKnown[bundleID] = state
  }
  /// Open System Settings from a card or an alert: the user is about to change the answer, so
  /// the remembered one is dropped. Back in Brok, the card reads macOS again, and when macOS
  /// cannot say (the app is closed) it shows a plain Allow.
  func openAutomationSettings(for app: String?) {
    if let app, let bundleID = ApprovalCopy.bundleID(for: app) { automationKnown[bundleID] = nil }
    MacAccess.openSettings(.automation)
  }
  /// Reads the Automation permission again for each waiting card (the user may have come back
  /// from System Settings).
  func refreshAutomation() {
    let waiting = approvals.filter { $0.app != nil }
    guard !waiting.isEmpty else { return }
    Task {
      for approval in waiting {
        let read = await automationState(approval.app)
        if let i = approvals.firstIndex(where: { $0.id == approval.id }),
          approvals[i].automation != read.state || approvals[i].automationLive != read.live {
          approvals[i].automation = read.state
          approvals[i].automationLive = read.live
        }
      }
    }
  }

  // MARK: the one-time consent card

  /// What a run hears when Stop everything (or the pause) ended its wait for the consent card.
  static let stoppedStep = "The user stopped Brok, so this step did not run. Do not retry it."

  /// Before the first routine step that would have asked: callers call it only once the policy
  /// judged a step routine (.auto), and judge it again after, since the answer may be Ask before
  /// every step. When a fresh install was given Only risky steps without confirming it
  /// (`brok.approvals.defaulted`), Brok says so once and waits for OK or Ask before every
  /// step. Today's default is Every step, so this never shows unless that default is raised.
  /// False when the step must not go on: Stop everything ended the wait, or Brok is paused.
  func settleConsent(thread: String?) async -> Bool {
    #if DEBUG
    if autopilotOverride != nil { return true }
    #endif
    guard ApprovalLevel.showsConsent(
      defaulted: GateSettings.shared.bool(forKey: ApprovalLevel.defaultedKey), level: level)
    else { return true }
    // Inside a socket call the step stops waiting before the caller does (SocketCall).
    let call = SocketCall.live
    let left: TimeInterval? = call?.life(.infinity)
    if call != nil, left == nil { return false }
    // Wherever the user is, as an approval is; the alert only when no screen can show the bar.
    let placement = answerPlacement()
    if placement == .alert {
      let alert = NSAlert()
      alert.messageText = ApprovalLevel.consentTitle
      alert.informativeText = ApprovalLevel.consentBody
      alert.addButton(withTitle: ApprovalLevel.consentKeep)
      alert.addButton(withTitle: ApprovalLevel.consentAskEvery)
      NSApp.activate(ignoringOtherApps: true)
      // Closed with no choice made when the call stops waiting.
      let timeout = DispatchWorkItem {
        if NSApp.modalWindow === alert.window {
          NSApp.stopModal(withCode: NSApplication.ModalResponse(rawValue: AlertVerdict.timeoutCode))
        }
      }
      if let left { DispatchQueue.main.asyncAfter(deadline: .now() + left, execute: timeout) }
      let response = alert.runModal()
      timeout.cancel()
      if response.rawValue != AlertVerdict.timeoutCode {
        setLevel(response == .alertFirstButtonReturn ? .riskyOnly : .everyStep)
      }
      let inTime = call?.waiting() ?? true
      return inTime && !state.paused
    }
    if !consentWaiting {
      consentDeferred = placement == .notificationOnly
      consentNotified = false
    }
    consentWaiting = true
    if placement.showsBar { showForAnswer() }
    // Out of view, a notification says so once (the slim line announces it in the window).
    if placement.notifies { notifyConsent(thread: thread) }
    let id = UUID()
    if let call, let left {
      Task { @MainActor [weak self] in
        try? await Task.sleep(nanoseconds: UInt64(left * 1_000_000_000))
        self?.dropConsentWaiter(id, call)
      }
    }
    let proceed = await withCheckedContinuation { consentWaiters.append((thread, $0, id)) }
    let inTime = call?.waiting() ?? true
    return proceed && inTime && !state.paused
  }
  /// The socket call behind a step stopped waiting: that step goes no further, and the card
  /// closes once no other step waits on it.
  private func dropConsentWaiter(_ id: UUID, _ call: SocketCall) {
    guard let at = consentWaiters.firstIndex(where: { $0.id == id }) else { return }
    let entry = consentWaiters.remove(at: at)
    if consentWaiters.isEmpty { consentWaiting = false }
    call.closedUnanswered()
    entry.waiter.resume(returning: false)
  }
  /// The card's answer (`proceed`), or Stop everything (which leaves the level as it was and
  /// lets no waiting step go on).
  /// With `thread`, only the steps that thread's run asked (Stop on Brok's reply); the card
  /// stays while other steps still wait on it.
  func finishConsent(proceed: Bool, thread: String? = nil) {
    let finishing = consentWaiters.filter { thread == nil || $0.thread == thread }
    consentWaiters.removeAll { thread == nil || $0.thread == thread }
    if consentWaiters.isEmpty { consentWaiting = false }
    for entry in finishing { entry.waiter.resume(returning: proceed) }
  }
}
