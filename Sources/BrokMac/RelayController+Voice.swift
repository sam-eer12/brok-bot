import AVFoundation
import AppKit
import Combine
import BrokKit
import Speech
import SwiftUI
import UniformTypeIdentifiers

/// Voice: listening for “Brok”, dictation into the panel, and Brok speaking its replies.
extension RelayController {
  // MARK: Say “Brok”

  /// WakeListener heard the name, or more words after it: the bar shows them as they come.
  func wakeHeard(_ words: String) {
    if wakeWords == nil {
      wakeOpenedBar = panel?.isVisible != true
      micNotice = false
      show()
    }
    wakeWords = words
  }
  /// The request after the name ended: `words` go to Brok as if typed in the bar (empty: nothing
  /// was said, or it was cancelled or paused). `dismiss`: a bar the wake phrase opened goes again
  /// when nothing was sent.
  func wakeFinished(_ words: String, dismiss: Bool) {
    guard wakeWords != nil else { return }
    wakeWords = nil
    let opened = wakeOpenedBar
    wakeOpenedBar = false
    if !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      sendFromBar(words)
    } else if dismiss, opened, panel?.isVisible == true {
      hide()
    }
  }
  /// Cancel on the bar while it listens after “Brok”: nothing is sent.
  func cancelWake() { WakeListener.shared.cancel() }

  /// The field takes the keyboard.
  func startWriting() {
    NotificationCenter.default.post(name: RelayWindow.focus, object: nil)
  }
  /// Sends what was written to Brok. The reply grows under the bar, in place: Brok's window
  /// is never brought forward. When Brok's chat already shows in the window in front, the bar
  /// goes and the reply streams there.
  func sendWriting() {
    let text = summonDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    // A waiting question is answered on its card under the bar (`BrokReplyCard`), so the bar's words are always a new message.
    switch relay.messagePlan(text, hasAttachments: false, answersQuestion: false) {
    case .fill(let words):
      summonDraft = words
    case .refuse(let why):
      barRefusal = why
      ChatAnnouncement.post(why, priority: .high)
    case .answer(let words), .send(let words):
      summonDraft = ""
      sendFromBar(words)
    }
  }
  /// A message from the bar, typed or spoken (⌥Space held, then let go): it goes to Brok and
  /// its reply card grows under the bar; with Brok's chat in front, the bar goes and the reply
  /// streams there.
  /// An in-window address-field request can carry its page explicitly. Other bar entry points
  /// supply none, so the global ⌥Space bar never inherits a tab from the main window.
  /// "Send what you say to the assistant it fits" (Settings › Ask from any app): on unless off.
  static var voiceRoutingOn: Bool { UserDefaults.standard.object(forKey: VoiceRoute.settingKey) as? Bool ?? true }

  /// `spoken`: the words came from holding the shortcut, so they are routed by what they say.
  /// `shown`: what the person selected or pointed at during that hold (`ScreenContextCapture`),
  /// which rides with the words as attachments. `opensChat`: the words came from the voice pill, so
  /// Brok's chat comes forward showing them, wherever the person was; a stop never brings it.
  func sendFromBar(
    _ words: String, page: BrokPage? = nil, spoken: Bool = false, shown: ScreenContextCapture.Captured? = nil,
    opensChat: Bool = false
  ) {
    var text = words.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else {
      // Nothing was heard: what the hold took goes nowhere.
      if let shown { ComposerContext.discard(shown.filePaths, keeping: []) }
      return
    }
    // Spoken words and the address field's never pass through the draft, which clears it.
    barRefusal = nil
    var shown = shown
    let showing = shown.map { !$0.context.isEmpty || $0.context.missedPicture } ?? false
    // A task the assistant in front started counts: “cancel that” said while one works is a stop too.
    let running = relay.working || relay.liveTasks > 0
    // The bar in a window (⌘E) belongs to the chat it sits over: its words stay there.
    let route = spoken && Self.voiceRoutingOn && !inWindow
      ? VoiceRoute.plan(
        text, team: relay.team, chatInFront: chatInFront(), showing: showing, running: running,
        busy: relay.workingElsewhere)
      : nil
    // A stop is the whole message: with what the hold took, `ask` would send it instead of stopping.
    // Routed words are judged by the assistant they reach (`VoiceRoute.stop`).
    let stop = route?.stop ?? RelayStop.stops(text, overShown: showing, running: running)
    // The pill brings the chat forward. A stop never does, wherever the person was.
    let bringChat = opensChat && !stop
    if stop, let taken = shown {
      ComposerContext.discard(taken.filePaths, keeping: [])
      shown = nil
    }
    let attachments: [BrokAttachment] = shown.map { $0.context.isEmpty ? [] : $0.attachments } ?? []
    // The pointer was on a picture Brok could not read: the words wait in the chat's message
    // box with what else was shown, and the person drags the picture in beside them. They wait
    // as the mention their route made, so sending them later still reaches who they were for.
    if let shown, shown.context.missedPicture {
      for item in attachments { BrokSurface.main.attach(item) }
      BrokRouter.show(draft: route?.message ?? text)
      ToastCenter.shared.show(ScreenContext.dragPictureNotice)
      hide(deferring: false)
      return
    }
    let trail = inWindow ? nil : ScreenTrailWatch.shared.attachment()
    var message = text
    var sentTo: String?
    if var route {
      if route.message != route.words, !relay.bringMentioned(route.message) {
        // The assistant in front is still working: `ask` says so and keeps the words in the
        // composer, as for a typed mention. Nothing is sent to the wrong assistant.
        guard stop else {
          relay.ask(route.message, attachments: attachments, page: page, inWindow: inWindow)
          if bringChat { chatForward() }
          return
        }
        // A stop never waits: it goes on without the name, as a plain stop from the chat in front.
        route.message = route.words
        route.to = nil
      }
      // The route's words, not what was heard: a stop said to the one in front goes without the name.
      message = route.message
      text = route.words
      sentTo = route.to
      if let to = route.to { relay.note("Spoken words went to \(to)", .auto) }
      // Only a name was said: that chat is open now, and there is nothing to send.
      guard !text.isEmpty else {
        relay.ask(message, attachments: attachments, page: page, inWindow: inWindow)
        return
      }
    }
    // Taken before the message goes: the turn answering it is the first after these.
    let before = Set(relay.transcript.filter { $0.role == "you" }.map(\.id))
    if !inWindow {
      GuideCenter.shared.record(.barSent)
      HintCenter.shared.recordBarUsed()
      HintCenter.shared.recordInteraction()
    }
    // A stop, a command, held or refused words start no turn, so they offer nothing.
    if relay.ask(message, attachments: attachments, trail: trail, page: page, inWindow: inWindow), !inWindow {
      relay.offerFollowIfUseful()
    }
    barStepAside?.cancel()
    barTurnThread = nil
    barTurnNotifies = false
    if !inWindow, opensChat || chatInFront() {
      barExchange = nil
      // The chat in front shows what waits, so nothing counts as put off.
      hide(deferring: false)
      if bringChat { chatForward() }
      return
    }
    barExchange = BarExchange(prompt: text, at: Date(), to: sentTo, before: before)
    answerOnly = false
    // The in-window bar is in the chat's own window; a held message has no turn to wait for.
    if !inWindow, relay.working {
      barTurnThread = relay.threadID
      watchBarTurn()
    }
  }
  /// Every `BarWork.patience` seconds while the bar's turn runs: the bar goes once no words are
  /// arriving, and the work runs on behind it. A quick answer ends this with the bar still up.
  private func watchBarTurn() {
    barStepAside = Task { [weak self] in
      var words = 0
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(BarWork.patience))
        guard !Task.isCancelled, let self, self.panel?.isVisible == true, let exchange = self.barExchange else { return }
        let relay = self.relay
        guard relay.working else { return }
        let now = BrokBarReply.replies(relay.run?.transcript ?? relay.transcript, exchange: exchange)
          .reduce(0) { $0 + $1.text.count }
        let waits = !relay.approvals.isEmpty || relay.consentWaiting || !relay.questionForms.isEmpty
          || !relay.dueReminders.isEmpty || !relay.missedRuns.isEmpty || MacApproval.isOpen
        let busy = !self.summonDraft.isEmpty || self.holding || self.dictation.recording || self.wakeWords != nil || self.callMode
        if BarWork.stepsAside(
          wordsBefore: words, wordsNow: now, working: true, waitsOnPerson: waits, personBusy: busy,
          canNotify: TaskNotifications.shared.canReach)
        {
          self.hide()
          return
        }
        words = now
      }
    }
  }
  /// The turn answering the bar ended: one notification when the bar went meanwhile and the reply
  /// isn't on screen. A message queued behind it goes first, and this waits for its turn.
  private func finishBarTurn(_ run: AgentRun) {
    guard let thread = barTurnThread, run.spec.relay, run.spec.threadID == thread else { return }
    if relay.threadID == thread, relay.working { return }
    let notifies = barTurnNotifies
    barTurnThread = nil
    barTurnNotifies = false
    guard notifies, panel?.isVisible != true, !(NSApp.isActive && Self.chatOnScreen) else { return }
    let ending: BarWork.Ending
    switch run.record.outcome {
    case .stopped: ending = .stopped
    case .stuck: ending = .failed
    default: ending = run.usageLimit != nil || run.signedOut ? .failed : .finished
    }
    let reply = barExchange.flatMap { BrokBarReply.replies(run.transcript, exchange: $0).last?.text }
      .flatMap { AgentHub.firstSentence(ChatBubbles.plain(ChatBubbles.withoutPartialTag($0))) }
    let owner: String = relay.assistantOwning(thread: thread) ?? relay.team.activeID
    guard let notice = BarWork.notice(
      name: relay.profileName(owner), ending: ending, reply: reply, readPersonal: relay.agent.readsPersonal(thread: thread))
    else { return }
    let card = FinishNotice.reply(
      assistant: owner, thread: thread, who: notice.title, asked: barExchange?.prompt ?? "Your message", summary: notice.body,
      failed: ending == .failed, at: Date())
    TaskNotifications.shared.post(
      threadID: thread, title: notice.title, body: notice.body, always: true, result: true, notice: card)
  }
  /// A finish notification's Show result: the reply where the person is, without bringing
  /// Brok's window forward. The dock's chat when the dock is on, else the bar with the reply
  /// it still holds; false when neither can show it, and the chat opens instead.
  func showResult(thread: String) -> Bool {
    if AssistantDock.enabled, AssistantDock.shared.openChat(forThread: thread) { return true }
    guard RelayOrchestrator.enabled, let exchange = barExchange, relay.threadID == thread else { return false }
    // A bar that was put away lets go of an exchange older than `exchangeKept` as it reopens
    // (`present`): it has no reply to show then, and the chat opens instead.
    let running = barTurnThread != nil && relay.working
    if panel?.isVisible != true, !running, Date().timeIntervalSince(exchange.at) > Self.exchangeKept { return false }
    barExchange?.collapsed = false
    show(focus: false)
    return true
  }
  func makeHologramWindow() -> NSPanel {
    let window = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: Self.hologramWidth, height: Self.hologramHeight),
      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = false
    window.level = .floating
    window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    window.hidesOnDeactivate = false
    // Only light: clicks go to whatever is behind it.
    window.ignoresMouseEvents = true
    let host = NSHostingView(rootView: RelayFloatingHologram(relay: relay, controller: self, dictation: dictation))
    host.sizingOptions = []
    host.frame = NSRect(x: 0, y: 0, width: Self.hologramWidth, height: Self.hologramHeight)
    host.autoresizingMask = [.width, .height]
    window.contentView = host
    return window
  }

  // MARK: voice

  func ended(_ run: AgentRun) {
    finishBarTurn(run)
    // A reply Brok gave while its chat was nowhere on screen: the row's accent dot.
    if run.spec.threadID == relay.threadID, run.record.outcome == .done, !Self.chatOnScreen {
      BrokSurface.main.unread = true
    }
    // A reply the person watched arrive is read.
    if run.spec.threadID == relay.threadID, Self.chatOnScreen { relay.chatRead(silent: true) }
    // A task finished out of sight while the window is in front: a toast says so.
    BrokFinishToast.ended(run, relay: relay)
    // The hologram bursts when delegated work is done and fractures when a run fails.
    if relay.isChild(run.spec.threadID) || run.spec.threadID == relay.threadID {
      if run.record.outcome == .stuck { avatarEvents.send(.failed) }
      else if run.record.outcome == .done, relay.isChild(run.spec.threadID) { avatarEvents.send(.done) }
    }
    guard run.spec.threadID == relay.threadID, callMode || UserDefaults.standard.bool(forKey: Self.speakKey),
      run.record.outcome != .stopped,
      let reply = run.transcript.last(where: { $0.role == "assistant" && !$0.text.isEmpty })?.text
    else { return }
    let words: String = ChatBubbles.plain(reply)
    if speak(words) { heldReply = nil } else if callMode { heldReply = words }
  }
  /// False when nothing was spoken because a microphone is open.
  @discardableResult func speak(_ text: String) -> Bool {

    // Half-duplex: nothing is spoken while a microphone is open (a hold, listening, or a request
    // after “Brok”).
    guard !holding, !dictation.recording, wakeWords == nil else { return false }
    // A check reads nothing aloud, although it sees the person's read-aloud setting.
    guard !RunMode.checking else { return true }
    guard let next = SpeechDelivery.callUtterance(text) else { return false }
    voice.stopSpeaking(at: .immediate)
    utterance = next
    cloudVoice.stop()
    // The wake phrase's microphone closes before the first word.
    WakeListener.shared.refresh()
    let provider = VoiceProvider.chosen
    guard provider != .mac else { voice.speak(next); return true }
    // The utterance stays the half-duplex token while the cloud voice plays it.
    cloudVoice.speak(next.speechString, provider: provider,
      started: { [weak self] in self?.speaking = true },
      level: { [weak self] in self?.avatarEvents.send(.word($0)) },
      finished: { [weak self] in self?.spoke(ObjectIdentifier(next)) },
      failed: { [weak self] error in
        guard let self, self.utterance === next else { return }
        self.voice.speak(next)
        ToastCenter.shared.show(error.localizedDescription, id: "cloud-voice")
      })
    return true
  }
  func stopSpeaking() {
    voice.stopSpeaking(at: .immediate)
    if utterance != nil {
      utterance = nil
      spokeUntil = Date()
      WakeListener.shared.refresh()
    }
    // After the token is cleared, so the player's end does not start a held reply.
    cloudVoice.stop()
  }
  /// The current utterance ended on its own: the echo guard counts from now.
  /// `ended` is the utterance's identity: the utterance itself stays with the synthesizer.
  private func spoke(_ ended: ObjectIdentifier) {
    // The wake phrase listens again `CallVoice.echoGuard` after the last word.
    defer { WakeListener.shared.refresh() }
    speaking = false
    guard utterance.map(ObjectIdentifier.init) == ended else { return }
    utterance = nil
    spokeUntil = Date()
    speakHeld()
  }

  nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
    Task { @MainActor in self.speaking = true }
  }
  nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
    let ended = ObjectIdentifier(utterance)
    Task { @MainActor in self.spoke(ended) }
  }
  nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
    let ended = ObjectIdentifier(utterance)
    Task { @MainActor in self.spoke(ended) }
  }
  /// Each word makes the hologram's voice meter leap; longer words leap higher.
  nonisolated func speechSynthesizer(
    _ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange, utterance: AVSpeechUtterance
  ) {
    let strength = min(1, 0.35 + Double(range.length) / 10)
    Task { @MainActor in self.avatarEvents.send(.word(strength)) }
  }
}
