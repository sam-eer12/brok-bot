import AVFoundation
import AppKit
import Combine
import BrokKit
import Speech
import SwiftUI
import UniformTypeIdentifiers

/// Relay on screen: a floating panel over every app and Space (⌥Space by default), a menu bar
/// item, and the kill switch (⌃⌥⌘.). The panel does not activate Brok, so the app the user
/// was in stays in front behind it.
@MainActor final class RelayController: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
  static private(set) var shared: RelayController?
  let relay: RelayOrchestrator
  var panel: RelayWindow?
  /// The panel's hologram, on its own transparent window standing on the panel's top edge.
  private var hologramWindow: NSPanel?
  nonisolated static let hologramHeight: CGFloat = 230
  nonisolated static let hologramWidth: CGFloat = 400
  /// The summon bar under the hologram: a field, or what it hears while ⌥Space is held.
  static let barSize = NSSize(width: 420, height: 40)
  /// The hologram's size on a screen whose visible height is `screenHeight`: 400 by 230 up to
  /// 820 points, and larger in step with a taller screen, up to half again.
  nonisolated static func hologramSize(screenHeight: CGFloat) -> NSSize {
    let scale: CGFloat = max(1, min(1.5, screenHeight / 820))
    return NSSize(width: (hologramWidth * scale).rounded(), height: (hologramHeight * scale).rounded())
  }
  /// What the user is writing in the summon bar; kept while it is put away.
  @Published var summonDraft = "" {
    didSet { if summonDraft != oldValue { barRefusal = nil } }
  }
  /// Why the bar kept its words (`MessagePlan.refuse`), for the line under it: a toast draws only in Brok's window.
  @Published var barRefusal: String?
  /// The reason to draw: gone once the same words would go, as when a mention's wait ends.
  var barRefusalShown: String? {
    barRefusal == nil ? nil : relay.messagePlan(
      summonDraft.trimmingCharacters(in: .whitespacesAndNewlines), hasAttachments: false, answersQuestion: false).refusal
  }
  private var status: NSStatusItem?
  private var summon: GlobalHotKey?
  private var kill: GlobalHotKey?
  private var fnWatch: FnKeyWatch?
  private var watch: AnyCancellable?
  let voice = AVSpeechSynthesizer()
  let cloudVoice = CloudVoicePlayer()
  /// Hold-to-talk: one recognizer for the panel's microphone and for holding the shortcut.
  let dictation = Dictation()
  /// The pill a hold shows when no bar is up (VoicePillPanel.swift).
  let voicePill = VoicePillController()
  /// What the recognizer heard so far while the shortcut is held.
  @Published var heard = ""
  /// Call mode: a hands-free loop where replies are read aloud and the mic is a big button.
  @Published var callMode = false {
    didSet {
      guard callMode != oldValue else { return }
      voiceReadBack = nil
      // Nothing held or announced in one call carries into the next.
      heldReply = nil
      announcedCard = nil
      if callMode { announceCard(relay.approvals.first?.id) }
      // A call has the microphone: the wake phrase lets go of it until the call ends.
      WakeListener.shared.refresh()
    }
  }
  /// The card a spoken “allow” was read back for, waiting for “yes” (`CallVoice.readBackWindow`).
  @Published var voiceReadBack: UUID?
  var readBackAt = Date.distantPast
  /// The utterance being spoken, and when Brok last stopped speaking: the call's microphone
  /// opens only `CallVoice.echoGuard` after that.
  var utterance: AVSpeechUtterance?
  var spokeUntil = Date.distantPast
  /// Brok is speaking, or about to (the wake phrase keeps off the microphone meanwhile).
  var talking: Bool { utterance != nil || speaking }
  /// The call button's hold: its number, the card on screen when it began, and when the
  /// microphone opened (nil while the echo guard holds it shut).
  var callHold = 0
  var holdCard: UUID?
  var micOpenedAt: Date?
  /// The hold whose microphone last recognised words: text from any other hold or session never
  /// counts as this hold's answer.
  var heardHold = 0
  /// The hold whose words are being finished: its own microphone closing must not speak over it.
  var releasingHold: Int?
  private var cardWatch: AnyCancellable?
  private var micClosedWatch: AnyCancellable?
  /// The card whose question was last read aloud, and a reply refused while a microphone was
  /// open: both are spoken when the hold ends.
  var announcedCard: UUID?
  var heldReply: String?
  private var progressWatch: AnyCancellable?
  var lastProgressStep: String?
  var lastProgressAt = Date.distantPast
  /// Relay reads a reply aloud.
  @Published var speaking = false
  /// The floating panel is on screen: the column's hologram behind it holds still meanwhile.
  @Published private(set) var panelShown = false
  /// What was last asked from the bar, which its reply card follows. Reopened within two minutes,
  /// the bar shows it collapsed to one line; after that it goes.
  struct BarExchange: Equatable {
    let prompt: String
    let at: Date
    /// Who spoken words went to, when the route chose (`VoiceRoute`): shown under them as "To Scout".
    var to: String? = nil
    /// Your messages already in Brok's chat when this was sent: the turn that answers it is the
    /// first one after them, whatever words it carries (a message sent while Brok works goes
    /// with “I interrupted you…”).
    var before: Set<String> = []
    var collapsed = false
  }
  @Published var barExchange: BarExchange?
  /// How long after it was asked a put-away bar still holds its last exchange.
  static let exchangeKept: TimeInterval = 120
  /// The chat whose turn answers the bar's message, while that turn runs (BarWork).
  var barTurnThread: String?
  /// The bar went while that turn ran: its end gets one notification.
  var barTurnNotifies = false
  var barStepAside: Task<Void, Never>?
  /// The bar sits at the top centre of a window (⌘E in Compact Mode, a window with no room beside
  /// the page, a private or other window) rather than over every app: true for a private window.
  @Published private(set) var inWindowPrivate: Bool?
  var inWindow: Bool { inWindowPrivate != nil }
  /// The reply card's way to the chat: “Open in Brok” over other apps, “Show in chat” in
  /// Brok's own window.
  var openLabel: String { Self.openLabel(inWindow: inWindow) }
  static func openLabel(inWindow: Bool) -> String { inWindow ? "Show in chat" : "Open in Brok" }
  private weak var anchorWindow: NSWindow? {
    didSet { if anchorWindow !== oldValue { watchAnchor() } }
  }
  /// The in-window bar follows its window: it moves and resizes with it, and goes when the
  /// window closes or goes to the Dock.
  private var anchorWatch: [AnyCancellable] = []
  /// Say “Brok” (WakeListener): what was heard after the name, while the bar listens for the
  /// rest; nil otherwise. It is shown, never written into `summonDraft`.
  @Published var wakeWords: String?
  /// The wake phrase opened the bar: it goes again when nothing is sent.
  var wakeOpenedBar = false
  /// The first hold while macOS has not been asked about the microphone or speech: the bar says
  /// what is about to happen, asks, and sends nothing.
  @Published var micNotice = false
  var askingMic = false
  /// The bar has the keyboard (a tap puts it away); one that opened on its own for an approval,
  /// or lost the keyboard to a click elsewhere while a card waits, does not (a tap gives it).
  var barHasKeyboard = false
  /// The bar opened on its own for an answer: once nothing waits, it goes again.
  var answerOnly = false
  /// The top edge of the bar on screen; the reply card grows down from it.
  private var barTop: CGFloat = 0
  /// The bar's height with its reply card (the bar alone is 40 points).
  private var barHeight: CGFloat = RelayController.barSize.height
  /// Brok's chat is on screen in a window in front of the user (the bar may have the keyboard):
  /// a message sent from the bar is answered there, and the bar goes.
  var chatInFront: () -> Bool = { RelayController.chatInFront }
  /// Spoken words, finished and failed jobs, and look previews, for the hologram.
  let avatarEvents = PassthroughSubject<BrokStageEvent, Never>()
  /// The window's Relay column is on screen (its hologram can show a preview). A count, so two
  /// columns overlapping in a transition never leave it false.
  static var columnShown: Bool { columnCount > 0 }
  static var columnCount = 0
  /// Brok's chat is where the user can answer it: Brok is full or beside
  /// (`BrokLayout.place`) on its chat, not a task, its view is mounted, the app is active, and
  /// the main window is key and not covered by another window.
  static var chatOnScreen: Bool {
    guard BrokSurface.main.chatShowing, columnShown, NSApp.isActive, let window = (NSApp.delegate as? AppDelegate)?.window,
      window.isKeyWindow, window.isVisible, !window.isMiniaturized
    else { return false }
    return window.occlusionState.contains(.visible)
  }
  /// Brok's chat is on screen in its window, though another app may be in front (side by side).
  static var chatVisible: Bool {
    guard BrokSurface.main.chatShowing, columnShown, let window = (NSApp.delegate as? AppDelegate)?.window,
      window.isVisible, !window.isMiniaturized, window.attachedSheet == nil
    else { return false }
    return window.occlusionState.contains(.visible)
  }
  /// Brok's chat shows in the window in front (the ⌥Space bar may hold the keyboard over it).
  static var chatInFront: Bool {
    guard BrokSurface.main.chatShowing, columnShown, NSApp.isActive, let window = (NSApp.delegate as? AppDelegate)?.window,
      window.isMainWindow || window.isKeyWindow, window.isVisible, !window.isMiniaturized
    else { return false }
    return window.occlusionState.contains(.visible)
  }
  /// Brok's window is in front and key, whatever it shows. A sheet on it (Settings, the connect
  /// sheet) does not count: the slim line would sit under the sheet, so a card goes to the bar,
  /// which floats above it.
  static var windowKey: Bool {
    guard NSApp.isActive, let window = (NSApp.delegate as? AppDelegate)?.window, window.isVisible, !window.isMiniaturized,
      window.attachedSheet == nil
    else { return false }
    let key = NSApp.keyWindow
    return window.isKeyWindow || (key != nil && (key?.sheetParent === window || key?.parent === window))
  }
  /// The frontmost app is another app whose frontmost window covers its screen (full screen).
  static func frontAppFullScreen() -> Bool {
    guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid(),
      let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
      let front = list.first(where: {
        ($0[kCGWindowOwnerPID as String] as? Int32) == app.processIdentifier && ($0[kCGWindowLayer as String] as? Int) == 0
      }),
      let bounds = front[kCGWindowBounds as String] as? NSDictionary,
      let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary)
    else { return false }
    // Screens in the window list's coordinates: the origin at the top left of the first screen.
    let height = NSScreen.screens.first?.frame.height ?? 0
    let screens = NSScreen.screens.map { CGRect(x: $0.frame.minX, y: height - $0.frame.maxY, width: $0.frame.width, height: $0.frame.height) }
    return ApprovalPlacement.covers(window: rect, screens: screens)
  }
  /// Brok's chat is in an open window, even one behind another app or covered: a card waiting
  /// there is seen when the user comes back.
  static var chatShown: Bool {
    guard BrokSurface.main.chatShowing, columnShown, let window = (NSApp.delegate as? AppDelegate)?.window else { return false }
    return window.isVisible && !window.isMiniaturized
  }
  /// The row's accent dot clears once Brok's chat is on screen again, full or beside.
  static func markRead() {
    guard chatShown, BrokSurface.main.view == .chat else { return }
    BrokSurface.controller?.relay.chatRead()
    if BrokSurface.main.unread { BrokSurface.main.unread = false }
  }
  /// When the person last went to another app or closed or hid the window: the away card's time
  /// (`AwaySummaryCard`). Nil until then, as after a launch.
  static var leftAt: Date?
  private var activation: AnyCancellable?
  /// The app going to the background, and the window closing or going to the Dock: what moves
  /// a waiting card, or says that it waits.
  private var placement: [AnyCancellable] = []
  /// Whether anything waits on the user (an approval, the one-time card, a question, a reminder):
  /// a bar that opened by itself for it goes once nothing does.
  private var waitingWatch: AnyCancellable?
  var pressedAt: Date?
  var wasOpen = false
  var wasKey = false
  var holdTimer: Task<Void, Never>?
  /// A key is down, or Talk to Brok is listening for a click.
  var holding = false
  /// Opens Brok's window on a thread (set by the app delegate).
  var openThread: (String) -> Void = { _ in }
  /// Opens Settings on a category ("Relay", "Agents").
  var openSettings: (String) -> Void = { _ in }
  /// Brings Brok's window forward (the menu bar item with ⌥Space off).
  var openWindow: () -> Void = {}
  static let speakKey = "brok.relay.speak"
  /// Settings › Brok › Voice: short progress lines in a call (on), and answering low-risk
  /// questions by voice (off).
  static let speakProgressKey = "brok.relay.call.progress"
  static let voiceAnswersKey = "brok.relay.call.voiceAnswers"
  static var speakProgress: Bool { UserDefaults.standard.object(forKey: speakProgressKey) as? Bool ?? true }
  static var voiceAnswers: Bool { GateSettings.shared.bool(forKey: voiceAnswersKey) }
  static let columnKey = "brok.relay.column"
  /// UI previews: no shortcuts or menu bar item, only the panel's views.
  static var previewing = false
  /// The summon shortcut could not be registered (another app holds it); Settings says so.
  private(set) var summonTaken = false

  static func start(agent: AgentModel, browser: BrowserModel) {
    guard shared == nil else {
      shared?.install()
      return
    }
    let relay = RelayOrchestrator.start(agent: agent, browser: browser)
    let controller = RelayController(relay: relay)
    shared = controller
    // The launch restored the selected thread before Brok knew its own chats.
    agent.recheckBrokChat()
    controller.install()
  }
  private init(relay: RelayOrchestrator) {
    self.relay = relay
    super.init()
    relay.panelVisible = { [weak self] in self?.panel?.isVisible == true }
    relay.chatOnScreen = { Self.chatOnScreen }
    relay.chatShown = { Self.chatShown }
    // Back from System Settings: a card's Automation line reads the permission again.
    activation = NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      .sink { [weak relay] _ in
        relay?.refreshAutomation()
        Self.markRead()
      }
    // A card in the chat of a window behind another app waits there, with a notification; once
    // the window closes or goes to the Dock, the card moves to an alert.
    let center = NotificationCenter.default
    placement = [
      // To another app: a card on the slim line (Brok's chat not shown) moves to the bar, as a
      // new one would (F7); a card in a chat left open behind the other app waits there, with a
      // notification.
      center.publisher(for: NSApplication.didResignActiveNotification)
        .sink { [weak relay] _ in
          Self.leftAt = Date()
          relay?.cardsWaitUnseen()
          if !Self.chatShown { Self.reviewCardsSoon(relay) }
        },
      center.publisher(for: NSWindow.willCloseNotification)
        .merge(with: center.publisher(for: NSWindow.didMiniaturizeNotification))
        .filter { ($0.object as? NSWindow) === (NSApp.delegate as? AppDelegate)?.window }
        .sink { [weak relay] _ in
          Self.leftAt = Date()
          Self.reviewCardsSoon(relay)
        },
      // Back to a window whose chat shows (full or beside): the reply is read there.
      center.publisher(for: NSWindow.didBecomeKeyNotification)
        .merge(with: center.publisher(for: NSWindow.didDeminiaturizeNotification))
        .filter { ($0.object as? NSWindow) === (NSApp.delegate as? AppDelegate)?.window }
        .sink { _ in Self.markRead() },
    ]
    // Watched here, not in the bar's view: the card leaves the view in the same update.
    waitingWatch = relay.$approvals.map { !$0.isEmpty }
      .combineLatest(relay.$questionForms.map { !$0.isEmpty }, relay.$consentWaiting, relay.$dueReminders.map { !$0.isEmpty })
      .map { $0 || $1 || $2 || $3 }
      .removeDuplicates()
      .receive(on: RunLoop.main)
      .sink { [weak self] waiting in
        // (A bar you wrote in, or gave the keyboard, is no longer answer-only and stays.)
        guard let self, !waiting, self.answerOnly, self.panel?.isVisible == true else { return }
        self.hide()
      }
    relay.showPanel = { [weak self] in self?.show() }
    relay.showForAnswer = { [weak self] in self?.show(focus: false) }
    relay.windowKey = { Self.windowKey }
    relay.frontFullScreen = { Self.frontAppFullScreen() }
    relay.chatVisible = { Self.chatVisible }
    relay.previewLook = { [weak self] state, seconds in
      guard let self else { return false }
      self.avatarEvents.send(.preview(state, seconds))
      return self.panel?.isVisible == true || Self.columnShown
    }
    voice.delegate = self
    // In a call: each new card is read aloud, and a read-back for a card that went is dropped.
    cardWatch = relay.$approvals.map { $0.first?.id }.removeDuplicates().receive(on: RunLoop.main)
      .sink { [weak self] id in
        guard let self else { return }
        if self.voiceReadBack != id { self.voiceReadBack = nil }
        self.announceCard(id)
      }
    // Any microphone closing in a call: what it kept from being spoken is spoken now.
    micClosedWatch = dictation.$recording.removeDuplicates().filter { !$0 }.receive(on: RunLoop.main)
      .sink { [weak self] _ in self?.speakHeld() }
    // Steps on the agent tab board and the hub's tick while runs work: a short progress line.
    progressWatch = relay.browser.agentTabs.$runs.map { _ in () }
      .merge(with: relay.agent.hub.$now.map { _ in () })
      .receive(on: RunLoop.main)
      .sink { [weak self] in self?.sayProgress() }
    let previous = relay.agent.hub.onEnd
    relay.agent.hub.onEnd = { [weak self] run in
      previous?(run)
      self?.ended(run)
    }
  }
  /// Turns the shortcuts and menu bar item on or off to match Settings: the global shortcuts
  /// only with ⌥Space on; the menu bar item with ⌥Space or Keep Brok in the menu bar.
  func install() {
    // File › Stop Everything carries the same key in the window, with or without ⌥Space.
    (NSApp.delegate as? AppDelegate)?.refreshStopEverythingKey()
    guard !Self.previewing else { return }
    // The faces at the edge of the screen have their own switch, with ⌥Space on or off.
    AssistantDock.shared.install(relay: relay)
    ScreenSignals.shared.install(controller: self)
    ScreenTrailWatch.shared.refresh()
    // Say “Brok” needs ⌥Space: it follows it on or off.
    defer { WakeListener.shared.attach(self) }
    summon?.unregister()
    kill?.unregister()
    fnWatch?.stop()
    summon = nil
    kill = nil
    fnWatch = nil
    let global = RelayOrchestrator.enabled
    voicePill.onClick = { [weak self] in self?.talkFromMenu() }
    voicePill.onMicFailed = { [weak self] in self?.micFailed() }
    voicePill.rest(global && !RunMode.automated && Self.pillOn)
    // Checks and previews never touch the Mac's own Globe key setting.
    if !RunMode.automated { GlobeKey.apply(fnCalls: global && Self.fnCallOn) }
    guard global || RelayOrchestrator.menuBar else {
      if let status { NSStatusBar.system.removeStatusItem(status) }
      status = nil
      watch = nil
      hide()
      return
    }
    // A check or preview run never takes ⌥Space or Fn from the person's apps: a held key there
    // would start listening in a process with no speech permission text, and macOS ends it.
    if global, RunMode.automated {
      summonTaken = false
    } else if global {
      let defaults = UserDefaults.standard
      summon = GlobalHotKey(
        defaults.string(forKey: RelayOrchestrator.summonKey) ?? RelayHotKey.summon,
        release: { [weak self] in self?.summonReleased() }
      ) { [weak self] in self?.summonPressed() }
      summonTaken = summon == nil
      kill = GlobalHotKey(defaults.string(forKey: RelayOrchestrator.killKey) ?? RelayHotKey.killSwitch) { [weak self] in
        self?.killSwitch()
      }
      if Self.fnCallOn {
        fnWatch = FnKeyWatch(claimed: { PushToTalk.ownsFn }) { [weak self] in self?.fnCalled($0) }
      }
    } else {
      summonTaken = false
      hide()
    }
    if status == nil {
      let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
      item.button?.image = Self.trayMark(working: false)
      item.button?.target = self
      item.button?.action = #selector(statusClicked)
      item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
      status = item
    }
    // The bar is made now; the hologram's window, with its own web view and WebGL page, on the
    // first ⌥Space (`showHologram`), so a launch that never summons it never loads it.
    if global, panel == nil { panel = makePanel() }
    watch = relay.agent.hub.$runs.combineLatest(relay.agent.hub.$now, MacAwake.shared.$tasks, WakeListener.shared.$state)
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in self?.refreshStatus() }
  }
  var summonLabel: String {
    RelayHotKey.symbols(UserDefaults.standard.string(forKey: RelayOrchestrator.summonKey) ?? RelayHotKey.summon)
  }
  var killLabel: String {
    RelayHotKey.symbols(UserDefaults.standard.string(forKey: RelayOrchestrator.killKey) ?? RelayHotKey.killSwitch)
  }
  private func refreshStatus() {
    let working = relay.childRuns.filter(\.isActive).count + (relay.run != nil ? 1 : 0)
    // While the wake phrase has the microphone on, the mark carries a microphone.
    let listening = WakeListener.shared.state.micOn
    status?.button?.image = Self.trayMark(working: working > 0, listening: listening)
    status?.button?.title = working > 1 ? " \(working)" : ""
    status?.length = working > 1 || listening ? NSStatusItem.variableLength : NSStatusItem.squareLength
    let tip = working > 0 ? "Brok · working on \(working)"
      : RelayOrchestrator.enabled ? "Brok · \(summonLabel)" : "Brok"
    let lines = [MacAwake.shared.line, Self.wakeLine].compactMap { $0 }
    status?.button?.toolTip = ([tip] + lines).joined(separator: "\n")
  }
  /// What the wake phrase is doing, for the menu bar item; nil while it is off.
  static var wakeLine: String? {
    switch WakeListener.shared.state {
    case .off: return nil
    case .listening: return "Listening for “Brok”"
    case .hearing: return "Listening to you"
    case .paused(let why), .unavailable(let why): return "“Brok”: " + why
    }
  }
  // Brok's petal mark as a template image, so the menu bar tints it for light and dark.
  private static let trayMarks: [Bool: NSImage] = Dictionary(uniqueKeysWithValues: [false, true].map { working in
    let name = working ? "brok-mark-working" : "brok-mark"
    let image = Bundle.assets.url(forResource: name, withExtension: "svg", subdirectory: "Icons")
      .flatMap(NSImage.init(contentsOf:))
      ?? NSImage(systemSymbolName: working ? "sparkles" : "sparkle", accessibilityDescription: nil)!
    image.size = NSSize(width: 18, height: 18)
    image.isTemplate = true
    image.accessibilityDescription = "Brok"
    return (working, image)
  })
  /// The mark with a microphone after it: the wake phrase is listening.
  private static let listeningMarks: [Bool: NSImage] = trayMarks.mapValues { mark in
    let mic = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: nil)?
      .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold))
    let micSize = mic?.size ?? .zero
    let image = NSImage(size: NSSize(width: 18 + 3 + ceil(micSize.width), height: 18), flipped: false) { _ in
      mark.draw(in: NSRect(x: 0, y: 0, width: 18, height: 18))
      mic?.draw(in: NSRect(x: 21, y: (18 - micSize.height) / 2, width: micSize.width, height: micSize.height))
      return true
    }
    image.isTemplate = true
    image.accessibilityDescription = "Brok, listening for its name"
    return image
  }
  private static func trayMark(working: Bool, listening: Bool = false) -> NSImage {
    (listening ? listeningMarks : trayMarks)[working]!
  }
  @objc private func statusClicked() {
    if NSApp.currentEvent?.type == .rightMouseUp {
      let menu = NSMenu()
      // Settings › General › Keep the Mac awake while tasks run, while it holds the Mac awake.
      if let line = MacAwake.shared.line {
        menu.addItem(withTitle: line, action: nil, keyEquivalent: "").isEnabled = false
        menu.addItem(.separator())
      }
      // Settings › Voice › Say “Brok” to ask, while it is on: what it does now, and its off switch.
      if let line = Self.wakeLine {
        menu.addItem(withTitle: line, action: nil, keyEquivalent: "").isEnabled = false
        menu.addItem(withTitle: "Stop Listening for “Brok”", action: #selector(wakeOffFromMenu), keyEquivalent: "").target = self
        menu.addItem(.separator())
      }
      if RelayOrchestrator.enabled {
        menu.addItem(withTitle: "Ask Brok  \(summonLabel)", action: #selector(showFromMenu), keyEquivalent: "").target = self
        menu.addItem(
          withTitle: voicePill.pill.latched ? "Stop and Send" : "Talk to Brok", action: #selector(talkFromMenu), keyEquivalent: ""
        ).target = self
      }
      menu.addItem(withTitle: "Show Brok Window", action: #selector(windowFromMenu), keyEquivalent: "").target = self
      menu.addItem(.separator())
      menu.addItem(askBeforeMenuItem())
      menu.addItem(withTitle: "Stop Everything  \(killLabel)", action: #selector(killFromMenu), keyEquivalent: "").target = self
      menu.addItem(.separator())
      menu.addItem(withTitle: "Brok Settings…", action: #selector(settingsFromMenu), keyEquivalent: "").target = self
      menu.addItem(withTitle: "Quit Brok Bot", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
      status?.menu = menu
      status?.button?.performClick(nil)
      status?.menu = nil
    } else if RelayOrchestrator.enabled {
      toggle()
    } else {
      // Without ⌥Space there is no floating bar: a click brings the window.
      openWindow()
    }
  }
  @objc private func showFromMenu() { show() }
  /// Talk to Brok: the pill listens with no key held, and a click on it sends what was said.
  @objc func talkFromMenu() {
    guard !holding else {
      if voicePill.pill.latched { summonReleased() }
      return
    }
    if panel?.isVisible == true { hide() }
    ScreenContextCapture.shared.begin()
    wasOpen = false
    wasKey = false
    micNotice = false
    beginListen(latched: true)
  }
  /// The microphone or speech recognition could not start under the pill: the pill goes back to
  /// rest and the bar says why (it draws `dictation.error`). A talk from the button has no key to
  /// let go, so it ends here.
  private func micFailed() {
    let latched = voicePill.pill.latched
    voicePill.cancel()
    if panel?.isVisible != true { show() }
    if latched { summonReleased() }
  }
  @objc private func windowFromMenu() { openWindow() }
  @objc private func killFromMenu() { killSwitch() }
  @objc private func settingsFromMenu() { openSettings("Relay") }
  @objc private func wakeOffFromMenu() { GateSettings.shared.set(false, forKey: WakeListener.enabledKey) }
  /// “Brok Asks Before ›”: Every Step / Only Risky Steps / Proactive, the current one ticked.
  func askBeforeMenuItem() -> NSMenuItem {
    let item = NSMenuItem(title: "Brok Asks Before", action: nil, keyEquivalent: "")
    let submenu = NSMenu(title: "Brok Asks Before")
    for level in ApprovalLevel.chatChoices {
      let choice = submenu.addItem(withTitle: level.menuTitle, action: #selector(levelFromMenu(_:)), keyEquivalent: "")
      choice.target = self
      choice.representedObject = level.rawValue
      choice.state = relay.level == level ? .on : .off
    }
    item.submenu = submenu
    return item
  }
  @objc private func levelFromMenu(_ sender: NSMenuItem) {
    guard let raw = sender.representedObject as? String, let level = ApprovalLevel(rawValue: raw) else { return }
    setLevel(level)
  }

  /// “Brok asks before”. A level that asks less than Every step needs its confirmation every
  /// time it is chosen, as Full access does; Every step is immediate.
  func setLevel(_ level: ApprovalLevel) {
    // Choosing the current option is still an explicit choice. A freer level always waits for
    // its confirmation; cancelling it must not tick the guide or mark the level user-set.
    guard Self.confirms(level) else {
      relay.setLevel(.everyStep)
      return
    }
    let allowAll = level == .proactive
    let alert = NSAlert()
    alert.messageText = allowAll ? ApprovalLevel.allowAllConfirmTitle : ApprovalLevel.confirmTitle
    alert.informativeText = allowAll
      ? ApprovalLevel.allowAllConfirmBody(killLabel: killLabel) : ApprovalLevel.confirmBody(killLabel: killLabel)
    alert.addButton(withTitle: allowAll ? ApprovalLevel.proactive.composerTitle : ApprovalLevel.confirmButton)
    alert.addButton(withTitle: "Cancel")
    NSApp.activate(ignoringOtherApps: true)
    if alert.runModal() == .alertFirstButtonReturn { relay.setLevel(level) }
  }
  static func confirms(_ level: ApprovalLevel) -> Bool { level != .everyStep }
  func killSwitch() {
    relay.stopEverything(pause: true)
    ToastCenter.shared.show("Brok stopped everything. Reminders and alerts are paused until you ask Brok something again.")
    TaskNotifications.shared.post(threadID: relay.threadID, title: "Brok stopped", body: "Every task Brok started was stopped.", always: true)
  }

  /// Speech or the microphone has never been asked. A check can say which, and show no prompt.
  var microphoneNotAsked: () -> Bool = {
    SFSpeechRecognizer.authorizationStatus() == .notDetermined
      || AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined
  }
  /// Asks macOS for speech and the microphone. A check counts the ask and shows no prompt.
  var requestMicrophoneAccess: () -> Void = {
    SFSpeechRecognizer.requestAuthorization { _ in
      Task { @MainActor in _ = await AVCaptureDevice.requestAccess(for: .audio) }
    }
  }
  /// Opens the microphone for what a hold hears. A check can leave it shut.
  var startDictation: (Dictation, @escaping (String) -> Void) -> Void = { dictation, onText in
    dictation.start(onText: onText)
  }
  // MARK: panel

  func toggle() {
    if panel?.isVisible == true { hide() } else { show() }
  }
  func show() { show(focus: true) }
  /// The bar over every app. `focus`: it takes the keyboard (⌥Space, the menu bar; only with
  /// ⌥Space on). Without it, it shows for an approval or a question while Brok is out of view,
  /// ⌥Space on or off, and the app the user is in keeps the keyboard.
  func show(focus: Bool) {
    guard !focus || RelayOrchestrator.enabled else { return }
    // Already up (over every app or in a window): it stays where it is.
    let anchor = !focus && panel?.isVisible == true ? anchorWindow : nil
    present(focus: focus, anchor: anchor, isPrivate: inWindowPrivate ?? false)
  }
  /// ⌘E where Brok cannot show beside the page (Compact Mode, no room, a private or other
  /// window): the bar at the window's top centre, with the keyboard. ⌥Space need not be on.
  func showInWindow(_ window: NSWindow, isPrivate: Bool) {
    present(focus: true, anchor: window, isPrivate: isPrivate)
  }
  /// The bar's window, or none when it floats over every app.
  private func setAnchor(_ window: NSWindow?, isPrivate: Bool) {
    anchorWindow = window
    inWindowPrivate = window == nil ? nil : isPrivate
  }
  /// Forgets the window the bar sat in. `hide` does not, so the next in-window bar returns there
  /// until a global hold, or the window closing, calls this.
  func clearAnchor() {
    setAnchor(nil, isPrivate: false)
  }
  private func present(focus: Bool, anchor: NSWindow?, isPrivate: Bool) {
    let panel = self.panel ?? makePanel()
    self.panel = panel
    let moving = anchor !== anchorWindow || (anchor == nil) != (inWindowPrivate == nil)
    if !panel.isVisible || moving {
      setAnchor(anchor, isPrivate: isPrivate)
      answerOnly = !focus
      // Reopened within two minutes, the last exchange shows collapsed; after that it goes. While
      // its turn still runs it shows whole, however long ago it went: its progress and Stop.
      if let exchange = barExchange {
        if barTurnThread != nil, relay.working {
          barExchange?.collapsed = false
        } else if Date().timeIntervalSince(exchange.at) > Self.exchangeKept {
          barExchange = nil
        } else {
          barExchange?.collapsed = true
        }
      }
      if let anchor {
        place(panel, under: anchor)
      } else if let frame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame {
        // Room above the bar for the hologram that stands on it.
        barTop = frame.maxY - frame.height * 0.12 - (Self.hologramOn ? Self.hologramSize(screenHeight: frame.height).height - 8 : 0)
        panel.setFrame(NSRect(x: frame.midX - Self.barSize.width / 2, y: barTop - barHeight,
                              width: Self.barSize.width, height: barHeight), display: false)
      }
    }
    if focus { answerOnly = false }
    panel.orderFrontRegardless()
    if focus {
      panel.makeKey()
      barHasKeyboard = true
    } else if !panel.isKeyWindow {
      barHasKeyboard = false
    }
    panelShown = true
    // The hologram stands on a bar you summoned. One that opened by itself for an answer stays
    // still, without it, until you give it the keyboard: it may wait for hours.
    if anchor == nil && (focus || !answerOnly) { showHologram(over: panel) } else { hideHologram() }
    if focus { NotificationCenter.default.post(name: RelayWindow.focus, object: nil) }
  }
  /// The in-window bar sits under the window's own header row, at its top centre.
  private func place(_ panel: NSPanel, under anchor: NSWindow) {
    barTop = anchor.frame.maxY - 64
    panel.setFrame(NSRect(x: anchor.frame.midX - Self.barSize.width / 2, y: barTop - barHeight,
                          width: Self.barSize.width, height: barHeight), display: false)
  }
  private func watchAnchor() {
    anchorWatch = []
    guard let anchor = anchorWindow else { return }
    let center = NotificationCenter.default
    anchorWatch = [
      center.publisher(for: NSWindow.didMoveNotification, object: anchor)
        .merge(with: center.publisher(for: NSWindow.didResizeNotification, object: anchor))
        .sink { [weak self, weak anchor] _ in
          guard let self, let anchor, let panel = self.panel, panel.isVisible, self.anchorWindow === anchor else { return }
          self.place(panel, under: anchor)
        },
      // What waits in it is not put off: it is placed again (the bar over every app, or the
      // slim line) as the window goes.
      center.publisher(for: NSWindow.willCloseNotification, object: anchor)
        .merge(with: center.publisher(for: NSWindow.didMiniaturizeNotification, object: anchor))
        .sink { [weak self, weak anchor] _ in
          guard let self, self.anchorWindow === anchor, self.panel?.isVisible == true else { return }
          self.hide(deferring: false)
          self.clearAnchor()
        },
    ]
  }
  /// The bar previews draw the bar in the window as if it were up (in memory only):
  /// `--ui-brok-bar-reply` on the exchange just answered (`collapsed`: reopened, on one line;
  /// `window` or `private`: the in-window bar), `--ui-brok-bar-held` on a message held for an
  /// AI app, `--ui-brok-bar-mic` on the first hold's microphone notice, and
  /// `--ui-brok-bar-approval` opened on its own for the card.
  func previewBar() {
    guard BrokBarPreviewLayer.active else { return }
    let arguments = CommandLine.arguments
    panelShown = true
    if arguments.contains("--ui-brok-bar-reply") {
      let mode = arguments.drop(while: { $0 != "--ui-brok-bar-reply" }).dropFirst().first
      let prompt = RelayOrchestrator.previewBarPrompt
      // Every message of yours but the one the bar asked was there before it.
      let yours = relay.transcript.filter { $0.role == "you" }
      let asked = yours.last { $0.text == prompt }?.id
      barExchange = BarExchange(prompt: prompt, at: Date(), before: Set(yours.map(\.id).filter { $0 != asked }),
                                collapsed: mode == "collapsed")
      if mode == "window" || mode == "private" { inWindowPrivate = mode == "private" }
    } else if arguments.contains("--ui-brok-bar-held") {
      barExchange = BarExchange(prompt: RelayOrchestrator.previewHeldPrompt, at: Date())
    } else if arguments.contains("--ui-brok-bar-mic") {
      micNotice = true
    } else {
      answerOnly = true
    }
  }
  /// A tap on a bar that opened on its own: it takes the keyboard.
  func giveKeyboard() {
    guard let panel, panel.isVisible else { return startWriting() }
    panel.makeKey()
    barHasKeyboard = true
    answerOnly = false
    if anchorWindow == nil { showHologram(over: panel) }
    startWriting()
  }
  /// The reply card grew or shrank: the bar's top edge stays put and the card grows down.
  func fitBar(_ height: CGFloat) {
    let height = max(Self.barSize.height, ceil(height))
    barHeight = height
    guard let panel, abs(panel.frame.height - height) > 0.5 else { return }
    let top = panel.isVisible ? panel.frame.maxY : barTop
    panel.setFrame(NSRect(x: panel.frame.minX, y: top - height, width: panel.frame.width, height: height), display: true)
    if let hologramWindow, hologramWindow.parent === panel { placeHologram(hologramWindow, over: panel) }
  }
  /// Later, on a card in the bar: the bar goes, and the card waits in Brok's chat (the row says
  /// Needs you, and the notification stays in Notification Center).
  func later() {
    relay.deferWaiting()
    hide()
  }
  /// Open in Brok (or Show in chat): Brok's window comes forward, with Brok where it lives.
  func openInBrok() {
    // You brought the cards into the chat, not put them off: should they lose their place again
    // (the window closes or goes to the Dock), they are placed and announced anew.
    hide(deferring: false, review: false)
    // The chat is coming forward with the reply in it.
    barTurnNotifies = false
    openWindow()
    BrokRouter.openFromBar()
  }
  /// Brok's window comes forward with its chat showing, as Open in Brok does.
  func chatForward() {
    openWindow()
    BrokRouter.openFromBar()
  }
  /// A card's place may have gone (the column closed, the bar hid, the window closed): after the
  /// view has settled, cards no screen shows move to an alert.
  static func reviewCardsSoon(_ relay: RelayOrchestrator?) {
    guard let relay, !relay.approvals.isEmpty || !relay.questionForms.isEmpty || relay.consentWaiting else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak relay] in relay?.reviewHiddenCards() }
  }
  /// Puts the bar away. What waits in it (an approval, a question) waits in Brok's chat, put off
  /// (Esc, a tap of ⌥Space, Later). `deferring` false: brought into the chat instead (Open in
  /// Brok, a send with the chat in front), so it is placed again if it loses its place.
  /// `review` false: nothing is placed again now (the window is coming forward to show it).
  func hide(deferring: Bool = true, review: Bool = true) {
    defer { if review { Self.reviewCardsSoon(relay) } }
    barStepAside?.cancel()
    // Put away by a click elsewhere, Esc or the wait: the turn runs on and says when it ended.
    if barTurnThread != nil, relay.working, panel?.isVisible == true { barTurnNotifies = true }
    // A request after “Brok” goes with the bar, unsent.
    if wakeWords != nil {
      wakeOpenedBar = false
      WakeListener.shared.cancel()
    }
    if deferring, panel?.isVisible == true { relay.deferWaiting() }
    hideHologram()
    panel?.orderOut(nil)
    panelShown = false
    barHasKeyboard = false
    answerOnly = false
    micNotice = false
  }
  /// The hologram stands on the bar now (checks).
  var hologramVisible: Bool { hologramWindow?.isVisible == true }
  private func hideHologram() {
    if let hologramWindow {
      hologramWindow.parent?.removeChildWindow(hologramWindow)
      hologramWindow.orderOut(nil)
    }
  }
  static var hologramOn: Bool {
    UserDefaults.standard.object(forKey: RelayOrchestrator.hologramKey) as? Bool ?? RelayOrchestrator.hologramDefault
  }
  static func panelHeight(hologram: Bool) -> CGFloat { hologram ? 560 : 480 }
  private func makePanel() -> RelayWindow {
    let panel = RelayWindow(
      contentRect: NSRect(origin: .zero, size: Self.barSize),
      styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView], backing: .buffered, defer: false)
    panel.isFloatingPanel = true
    panel.level = .floating
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.isMovableByWindowBackground = true
    panel.hidesOnDeactivate = false
    panel.onEscape = { [weak self] in self?.hide() }
    // A click into the field of a bar that opened by itself: you are writing in it now, so it
    // keeps the keyboard's rules (a tap of ⌥Space puts it away, answering does not) and its
    // hologram.
    panel.onBecomeKey = { [weak self] in
      guard let self, let panel = self.panel, panel.isVisible, panel.isKeyWindow else { return }
      self.barHasKeyboard = true
      guard self.answerOnly else { return }
      self.answerOnly = false
      if self.anchorWindow == nil { self.showHologram(over: panel) }
    }
    // Like Spotlight: clicking elsewhere puts it away, unless an approval, a question or a
    // recording waits (then the bar stays, and a tap of ⌥Space gives it the keyboard again).
    panel.onResign = { [weak self] in
      guard let self else { return }
      self.barHasKeyboard = false
      guard self.relay.approvals.isEmpty, !self.relay.consentWaiting, self.relay.questionForms.isEmpty,
        !MacApproval.isOpen, !self.dictation.recording, !self.holding, self.wakeWords == nil
      else { return }
      self.hide()
    }
    let view = BrokBarContent(relay: relay, controller: self, dictation: dictation)
    let host = NSHostingView(rootView: view.font(UIStyle.font(13)))
    host.sizingOptions = []
    host.frame = panel.contentLayoutRect
    host.autoresizingMask = [.width, .height]
    panel.contentView = host
    return panel
  }

  /// Shows the hologram on nothing, standing on the panel's top edge; it moves with the panel.
  /// The window is kept once made, so the hologram is already running the next time.
  private func showHologram(over panel: NSPanel) {
    guard Self.hologramOn else { return }
    let window = hologramWindow ?? makeHologramWindow()
    hologramWindow = window
    placeHologram(window, over: panel)
    if window.parent !== panel {
      window.parent?.removeChildWindow(window)
      panel.addChildWindow(window, ordered: .above)
    }
    window.orderFront(nil)
  }
  /// The hologram stands on the bar's top edge, whatever the reply card under it does.
  private func placeHologram(_ window: NSPanel, over panel: NSPanel) {
    let size: NSSize = Self.hologramSize(screenHeight: (panel.screen ?? NSScreen.main)?.visibleFrame.height ?? 0)
    window.setFrame(
      NSRect(x: panel.frame.midX - size.width / 2, y: panel.frame.maxY - 8, width: size.width, height: size.height),
      display: false)
  }
}

/// `--ui-relay-panel` previews (release builds too): the panel over the window, as it floats over
/// another app.
struct RelayPreviewLayer: View {
  let controller: RelayController
  var body: some View {
    ZStack(alignment: .top) {
      Color.black.opacity(0.18).allowsHitTesting(false)
      RelayPanelView(relay: controller.relay, agent: controller.relay.agent, controller: controller)
        .font(UIStyle.font(13)).shadow(color: .black.opacity(0.35), radius: 30, y: 12).padding(.top, 90)
    }
  }
}

/// The panel takes typing without activating Brok; Esc hides it.
final class RelayWindow: NSPanel {
  static let focus = Notification.Name("BrokRelayFocus")
  var onEscape: (() -> Void)?
  var onResign: (() -> Void)?
  var onBecomeKey: (() -> Void)?
  override var canBecomeKey: Bool { true }
  override func becomeKey() {
    super.becomeKey()
    let action = onBecomeKey
    DispatchQueue.main.async { action?() }
  }
  override func resignKey() {
    super.resignKey()
    let action = onResign
    DispatchQueue.main.async { action?() }
  }
  override func cancelOperation(_ sender: Any?) { onEscape?() }
}
