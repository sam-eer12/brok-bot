import AVFoundation
import AppKit
import Combine
import BrokKit
import Speech
import SwiftUI
import UniformTypeIdentifiers

/// The summon shortcut: a tap opens or hides the panel, a hold talks to Brok.
extension RelayController {
  // MARK: the shortcut: tap to open or hide, hold to talk

  /// How long the shortcut is held before it listens.
  static let holdToTalk: UInt64 = 350_000_000
  /// Fn calls Brok as ⌥Space does, once “Ask from any app” is on. On unless turned off.
  /// The voice pill resting above the Dock between talks (Settings › Ask from any app, or by chat).
  nonisolated static let pillKey = "brok.relay.talkPill"
  static var pillOn: Bool { UserDefaults.standard.object(forKey: pillKey) as? Bool ?? true }
  static let fnCallKey = "brok.relay.fnCall"
  static var fnCallOn: Bool { UserDefaults.standard.object(forKey: fnCallKey) as? Bool ?? true }
  /// A hold of Fn has already waited `FnCallMachine.holdDelay`, so it listens as soon as ⌥Space would.
  private static let fnListenAfter = holdToTalk - UInt64(FnCallMachine.holdDelay * 1_000_000_000)
  func fnCalled(_ event: FnCallEvent) {
    switch event {
    case .tap:
      summonPressed()
      summonReleased()
    case .holdBegan: summonPressed(listenAfter: Self.fnListenAfter)
    case .holdEnded: summonReleased()
    case .cancelled: summonCancelled()
    }
  }
  func summonPressed(listenAfter: UInt64 = holdToTalk) {
    // Before the bar shows, while the person's own app is still in front: what they select or
    // point at from now until they let go may ride with what they say (off unless they turned
    // it on; a tap keeps nothing).
    ScreenContextCapture.shared.begin()
    pressedAt = Date()
    // The in-window bar is another place: ⌥Space opens the bar over every app instead.
    wasOpen = panel?.isVisible == true && !inWindow
    wasKey = wasOpen && barHasKeyboard
    micNotice = false
    // The real event, for anything learning the shortcut (onboarding advances on this).
    NotificationCenter.default.post(name: Notification.Name("BrokSummoned"), object: nil)
    // No bar yet: a tap opens it at the release, and a hold shows the pill instead (`beginListen`).
    holdTimer?.cancel()
    holdTimer = Task { [weak self] in
      try? await Task.sleep(nanoseconds: listenAfter)
      // A listen the menu bar button started is already on: this press only ends it.
      guard !Task.isCancelled, let self, self.pressedAt != nil, !self.holding else { return }
      self.beginListen()
    }
  }
  /// The press turned out to be part of another shortcut: what was heard is dropped, nothing is
  /// sent, and a bar this press opened goes away.
  private func summonCancelled() {
    ScreenContextCapture.shared.cancel()
    holdTimer?.cancel()
    pressedAt = nil
    if holding {
      holding = false
      askingMic = false
      if dictation.recording || dictation.starting { dictation.stop() }
      heard = ""
    }
    voicePill.cancel()
    micNotice = false
    if !wasOpen { hide() }
  }
  /// The call button: pressing ends whatever is being spoken (half-duplex — the mic is never
  /// open while Relay talks, and opens only `CallVoice.echoGuard` after it stopped), then
  /// listens until release.
  func callPressed() {
    stopSpeaking()
    holding = true
    heard = ""
    callHold &+= 1
    let hold = callHold
    holdCard = relay.approvals.first?.id
    micOpenedAt = nil
    let wait = spokeUntil.addingTimeInterval(CallVoice.echoGuard).timeIntervalSinceNow
    guard wait > 0 else { return openCallMic() }
    Task { [weak self] in
      try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
      guard let self, self.holding, self.callHold == hold else { return }
      self.openCallMic()
    }
  }
  private func openCallMic() {
    micOpenedAt = Date()
    let hold = callHold
    // Another session left running would make start toggle it off and hand back its words.
    if dictation.recording || dictation.starting { dictation.stop() }
    dictation.start { [weak self] text in
      guard let self, self.callHold == hold else { return }
      self.heardHold = hold
      self.heard = text
    }
  }
  func callReleased() {
    guard holding else { return }
    holding = false
    let opened = micOpenedAt
    let card = holdCard
    micOpenedAt = nil
    holdCard = nil
    let hold = callHold
    releasingHold = hold
    Task {
      // What the hold kept from being spoken: a reply that ended meanwhile, or a card that came.
      defer {
        if releasingHold == hold { releasingHold = nil }
        speakHeld()
      }
      let text = await dictation.finish()
      heard = ""
      // Released while the echo guard held the mic shut, or Brok spoke into the hold: nothing
      // that was heard counts.
      guard let opened, heardHold == hold, utterance == nil,
        opened >= spokeUntil.addingTimeInterval(CallVoice.echoGuard) else { return }
      let said = text.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !said.isEmpty else { return }
      // A spoken stop works with a card up, as it does without one.
      if RelayStop.isStop(said) { relay.ask(said); return }
      // A card on screen when the hold began: what was said answers it (or is a reply about it).
      if let card { answerByVoice(said, card: card, heardFrom: opened) } else { relay.ask(said) }
    }
  }
  /// A spoken answer to the call's current card. It must still be the card the hold began on;
  /// the answer goes through the card's own `answer` (RelayOrchestrator.answerByVoice).
  private func answerByVoice(_ said: String, card id: UUID, heardFrom opened: Date) {
    guard callMode, let card = relay.approvals.first, card.id == id else { return }
    // The “yes” must be heard after the read-back was given, inside its window.
    let awaiting = voiceReadBack == id && opened > readBackAt
      && Date().timeIntervalSince(readBackAt) <= CallVoice.readBackWindow
    let enabled = Self.voiceAnswers
    let reply = CallVoice.reply(to: CallVoice.heard(said), awaitingYes: awaiting,
                                allowable: CallVoice.allowable(card.effect, enabled: enabled), enabled: enabled)
    voiceReadBack = nil
    switch reply {
    case .answer(let human):
      let answered = relay.answerByVoice(id, human)
      guard answered else { if human == .yes { speak(CallVoice.needsClick) }; return }
      speak(human == .yes ? CallVoice.allowed : CallVoice.declined)
    case .readBack:
      // No read-back heard, no yes to wait for: a check's muted `speak` says it spoke.
      guard !RunMode.checking, speak(CallVoice.readBack(effect: card.effect ?? .unknown, site: card.site)) else { return }
      voiceReadBack = id
      let at = Date()
      readBackAt = at
      // Silence counts as no: the read-back lapses and the card keeps waiting for a click or voice.
      Task { [weak self] in
        try? await Task.sleep(nanoseconds: UInt64(CallVoice.readBackWindow * 1_000_000_000))
        guard let self, self.voiceReadBack == id, self.readBackAt == at else { return }
        self.voiceReadBack = nil
      }
    case .say(let line):
      speak(line)
    case .ignore: break
    }
  }
  /// In a call, once no microphone is open and nothing is being spoken: a reply that was refused
  /// meanwhile, else a card whose question was not read. Held speech is cleared only once spoken.
  func speakHeld() {
    guard callMode, !holding, releasingHold == nil, !dictation.recording, utterance == nil else { return }
    if let reply = heldReply {
      if speak(reply) { heldReply = nil }
    } else if let first = relay.approvals.first?.id, first != announcedCard {
      announceCard(first)
    }
  }
  /// In a call with progress speech on, a new card's question is read aloud, with how it can be answered.
  func announceCard(_ id: UUID?) {
    guard callMode, Self.speakProgress, let id, let card = relay.approvals.first(where: { $0.id == id }) else { return }
    if speak(CallVoice.question(title: card.title, allowable: CallVoice.allowable(card.effect, enabled: Self.voiceAnswers))) {
      announcedCard = id
    }
  }
  /// In a call, the newest step of Brok's run and the tasks it started, as a short line: at
  /// most one every `CallVoice.progressGap`, never over a card, the user's hold or other speech.
  func sayProgress() {
    guard callMode, Self.speakProgress else { return }
    let board = relay.browser.agentTabs.runs.values.filter { info in
      !info.ended && info.threadID.map { $0 == relay.threadID || relay.isChild($0) } == true
    }.compactMap(\.steps.last)
    let runs = ([relay.run].compactMap { $0 } + relay.childRuns.filter(\.isActive)).compactMap(\.steps.last)
    guard let step = (board + runs).max(by: { $0.time < $1.time }), step.id != lastProgressStep else { return }
    lastProgressStep = step.id
    let now = Date()
    guard relay.approvals.isEmpty, !holding, !dictation.recording, utterance == nil,
      step.failed == nil, now.timeIntervalSince(step.time) < CallVoice.progressGap,
      now.timeIntervalSince(lastProgressAt) >= CallVoice.progressGap,
      let line = CallVoice.progress(step.label)
    else { return }
    lastProgressAt = now
    speak(line)
  }

  func beginListen(latched: Bool = false) {
    GuideCenter.shared.record(.barHeld)
    HintCenter.shared.recordBarUsed()
    HintCenter.shared.recordInteraction()
    stopSpeaking()
    heard = ""
    // The first time: the bar says macOS will ask, and this hold sends nothing. A key stays down
    // until it comes up. A click has no key-up, so it must not enter `holding`: Talk to Brok
    // would ignore the next click.
    if microphoneNotAsked() {
      micNotice = true
      if !latched {
        holding = true
        askingMic = true
      }
      // The notice is the bar's: the pill has no room for words. show() also leaves the in-window
      // bar, which a pill never does (below).
      if !wasOpen { show() }
      requestMicrophoneAccess()
      if latched {
        holdTimer?.cancel()
        pressedAt = nil
        ScreenContextCapture.shared.cancel()
      }
      return
    }
    holding = true
    // A dictation from the panel's mic hands over to the hold; start alone would end it instead.
    if dictation.recording || dictation.starting { dictation.stop() }
    if !wasOpen {
      // The pill stands in for the bar and never calls show(), which is what used to drop the
      // window ⌘E left behind. A click (Talk to Brok, the pill) comes through here too.
      clearAnchor()
      voicePill.begin(dictation, latched: latched)
    }
    startDictation(dictation) { [weak self] text in self?.heard = text }
  }
  func summonReleased() {
    holdTimer?.cancel()
    pressedAt = nil
    guard holding else {
      ScreenContextCapture.shared.cancel()
      // A tap opens it for writing; a tap on a bar with the keyboard puts it away; a tap on one
      // that opened on its own (an approval) gives it the keyboard. Holding it talks.
      if wasKey { hide() } else if wasOpen { giveKeyboard() } else { show(); startWriting() }
      return
    }
    holding = false
    if askingMic {
      ScreenContextCapture.shared.cancel()
      askingMic = false
      return
    }
    voicePill.release()
    // Spoken words go as typed ones do: the reply grows under the bar (or in Brok's chat when
    // it is in front). They first find their assistant (`VoiceRoute`), since nobody says "@".
    Task { @MainActor in
      // The microphone closes at the release, before anything is waited for (`finish` closes it
      // before its first wait): nothing said while the screen is read joins the message. What was
      // shown is read while the words are finished, with the selection and the pointer where the
      // person left them.
      async let shown = ScreenContextCapture.shared.end()
      let text = await dictation.finish()
      heard = ""
      handOff(text, shown: await shown)
    }
  }
  /// `--ui-voice-pill`: the pill on a voice that rises and falls instead of a microphone. `idle`
  /// is the pill at rest, `listening` grows it and keeps its mark moving, `sent` lets go and its
  /// words take the real hand-off into Brok's chat.
  func previewVoicePill(_ stage: String) async {
    voicePill.rest(true)
    guard stage != "idle" else { return }
    try? await Task.sleep(nanoseconds: 600_000_000)
    voicePill.beginPreview()
    voicePill.micOpened()
    var tick = 0.0
    func speak(_ count: Int) async {
      for _ in 0..<count {
        tick += 1
        voicePill.hear(Float(abs(sin(tick * 0.45)) * (0.3 + 0.65 * abs(sin(tick * 0.09)))))
        try? await Task.sleep(nanoseconds: 33_000_000)
      }
    }
    guard stage == "sent" else {
      Task { while voicePill.pill.phase == .listening { await speak(30) } }
      return
    }
    // As if the person were in another app: the hand-off must bring Brok's chat forward.
    // The preview starts no RelayController wiring (main.swift), so the window is opened as the app does.
    openWindow = { (NSApp.delegate as? AppDelegate)?.showWindow() }
    (NSApp.delegate as? AppDelegate)?.window?.miniaturize(nil)
    await speak(45)
    voicePill.release()
    try? await Task.sleep(nanoseconds: 400_000_000)
    handOff("What is on my calendar this afternoon?", shown: nil)
  }
  /// What a hold or the button heard goes to Brok. With the pill up it decides (`VoicePill.end`),
  /// and Brok's chat comes forward with the message in it.
  func handOff(_ text: String, shown: ScreenContextCapture.Captured?) {
    guard voicePill.pill.shown else { return sendFromBar(text, spoken: true, shown: shown) }
    switch voicePill.end(heard: text) {
    case .send(let words):
      sendFromBar(words, spoken: true, shown: shown, opensChat: true)
    case .drop:
      // Nothing was said: what the hold took goes nowhere.
      sendFromBar("", spoken: true, shown: shown)
    }
  }
}
