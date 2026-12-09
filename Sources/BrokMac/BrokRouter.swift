import AppKit
import Combine
import BrokKit

/// Every way to reach Brok goes through here, so each kind of chat has one home:
/// - Brok's own chats show in the Brok surface (they become its current chat);
/// - tasks Brok started show where Brok is, in its task view (`BrokTaskView`);
/// - every other chat is a task tab.
/// Only `ask` sends (the address field's Ask Brok row); `show(draft:)` fills Brok's composer and
/// focuses it. The main view changes only for an explicit action (a click, a menu, a notification).
@MainActor enum BrokRouter {
  static weak var browser: BrowserModel?
  static weak var agent: AgentModel?
  /// Brings the main window forward (set by the app delegate; nil in checks).
  static var bringWindowForward: (() -> Void)?
  /// Set while the router itself opens a chat as a task tab, so AgentModel does not route it back.
  private(set) static var opensDirectly = false

  static func attach(browser: BrowserModel, agent: AgentModel) {
    self.browser = browser
    self.agent = agent
    // `@Published` sends before the value changes, so `browser.section` is still the old one
    // here: the view left for Brok full is the one ⌘J goes back to. Another selection ends a
    // peek in the same turn, before anything sets a new one.
    BrokPageChip.shared.attach(browser)
    watches = [
      browser.$section.removeDuplicates().sink { [weak browser] next in
        guard let browser, next != browser.section else { return }
        if next == ShellSection.brok {
          lastTab = browser.section
          // The page you leave for Brok full stays the chip's page for 10 minutes.
          BrokPageChip.shared.leaving(browser)
        }
        endPeek()
      },
      browser.$selected.removeDuplicates().sink { [weak browser] next in
        guard let browser, next != browser.selected else { return }
        endPeek()
      },
    ]
  }
  private static var watches: [AnyCancellable] = []
  /// The view in front before Brok full, for ⌘J's way back.
  private(set) static var lastTab: String?
  /// Opens a chat as an ordinary task tab, skipping the routing (the router and the task panel).
  static func direct(_ body: () -> Void) {
    let was = opensDirectly
    opensDirectly = true
    defer { opensDirectly = was }
    body()
  }

  /// Brok full: a new window, the last tab closed, or no tab left to show.
  static func home() {
    guard let browser else { return }
    browser.section = ShellSection.brok
  }

  /// The Brok row and the band tab: Brok full, always (even with Brok beside a page),
  /// its chat showing and its composer focused; a click while full only focuses it.
  static func showFull() {
    let surface = BrokSurface.main
    surface.view = .chat
    if BrokLayout.rowClick(place: surface.place) == .showFull { home() }
    surface.requestFocus()
  }

  /// ⌘E, File › Ask Brok, the petal and Brok buttons, the new-tab page's “Or ask Brok”, the
  /// slim line's Show: Brok's chat shows and its composer takes the keyboard. A draft fills the
  /// composer; nothing is sent. Brok beside stays beside; hidden, it peeks beside this tab
  /// (the saved choice stays); with no room it shows full.
  static func show(draft: String? = nil, attach: BrokAttachment? = nil) {
    let surface = BrokSurface.main
    surface.view = .chat
    if let draft = draft?.trimmingCharacters(in: .whitespacesAndNewlines), !draft.isEmpty {
      surface.draft = surface.draft.isEmpty ? draft : surface.draft + "\n" + draft
    }
    if let attach { surface.attach(attach) }
    reveal()
    surface.requestFocus()
  }

  /// ⌘E in the main window: Brok's chat, focused, as `show()` does; with no room for Brok
  /// beside the page (Compact Mode, a narrow window), the bar at the window's top centre instead,
  /// so the page stays as it is.
  static func askFromKeyboard() {
    let surface = BrokSurface.main
    if let browser, browser.section != ShellSection.brok, !surface.fits, let controller = RelayController.shared,
      let window = (NSApp.delegate as? AppDelegate)?.window
    {
      controller.showInWindow(window, isPrivate: false)
      return
    }
    show()
  }
  /// Open in Brok, on the ⌥Space bar's reply card: Brok's chat where it lives, beside when it
  /// is beside this tab, else full. (The window was brought forward first.)
  static func openFromBar() {
    let surface = BrokSurface.main
    surface.view = .chat
    if surface.place != .beside { home() }
    surface.requestFocus()
  }
  /// Asks Brok now: the address field's Ask Brok row. The reply shows where Brok is: beside
  /// (a peek when hidden), never a switch to full; with no room for Brok beside the page, in the
  /// in-window bar's reply card. `page` is the page chip's tab, when the chip is there.
  static func ask(_ text: String, page: BrokPage? = nil) {
    guard let relay = RelayOrchestrator.shared else { return }
    if page != nil { BrokPageChip.shared.markSeen() }
    let surface = BrokSurface.main
    if let browser, browser.section != ShellSection.brok, !surface.fits, let controller = RelayController.shared,
      let window = (NSApp.delegate as? AppDelegate)?.window
    {
      controller.showInWindow(window, isPrivate: false)
      controller.sendFromBar(text, page: page)
      return
    }
    relay.ask(text, page: page)
    surface.view = .chat
    reveal()
  }

  /// Puts the surface on screen: where Brok lives, a peek when hidden, full when there is no
  /// room. The main view stays unless Brok has to show full.
  private static func reveal() {
    let surface = BrokSurface.main
    apply(BrokLayout.askFromHidden(place: surface.place, fits: surface.fits))
  }

  // MARK: placement (Brok beside)

  /// Brok beside is the saved choice (`brok.relay.column`).
  static var besideOn: Bool {
    UserDefaults.standard.object(forKey: RelayController.columnKey) as? Bool ?? true
  }
  /// Brok beside only because something asked from this tab.
  static var peeking: Bool { BrokLayout.peeking(peek: BrokSurface.main.peek, besideOn: besideOn) }
  /// Where ⌘J goes back to from Brok full: the view before it, while it still has something
  /// to show (a page needs a tab, Brok's page needs one too).
  static var returnSection: String? {
    guard let browser else { return nil }
    func page() -> String? { browser.active.map { browser.isNew($0) ? ShellSection.start : ShellSection.browser } }
    switch lastTab {
    case nil, ShellSection.brok?, ShellSection.browser?, ShellSection.start?: return page()
    case ShellSection.agent?: return browser.agentTabs.focused == nil ? page() : ShellSection.agent
    case ShellSection.thread?: return agent?.openThreads.isEmpty == false ? ShellSection.thread : page()
    case let other?: return other
    }
  }
  /// ⌘J's title and what it does now.
  static var switchState: BrokSwitch {
    let surface = BrokSurface.main
    return BrokLayout.afterSwitch(place: surface.place, fits: surface.fits, hasTab: returnSection != nil)
  }
  /// ⌘J, Make full, Put beside: Brok full ⇄ beside (from hidden, beside turns on). The draft,
  /// the chat, the task in view and the hologram's engine live in the surface, so nothing is lost
  /// on the way.
  static func toggleFullBeside() {
    let state = switchState
    guard state.enabled else { return }
    apply(state.move)
    BrokSurface.main.requestFocus()
  }
  /// Hide (× in the side header): beside turns off, or a peek ends. The toast's Undo puts it back.
  static func hide() {
    let wasPeeking = peeking
    apply(BrokLayout.hide(peeking: wasPeeking))
    returnFocusToPage()
    showHiddenToast(undo: BrokLayout.undoHide(peeking: wasPeeking))
  }
  /// “Brok is hidden. Press ⌘J to bring it back.”, with Undo; it stays while the pointer or
  /// the keyboard is on it, and VoiceOver reads it. `--ui-brok-hidden` holds it on screen.
  static func showHiddenToast(undo: BrokMove = BrokMove(besideOn: true), duration: TimeInterval? = 8) {
    ToastCenter.shared.show(
      "Brok is hidden. Press ⌘J to bring it back.", id: "brok-hidden", actionTitle: "Undo",
      duration: duration, opaque: true
    ) { apply(undo) }
  }
  /// Keep beside (the peek's pin): the peek becomes the saved choice.
  static func keepBeside() { apply(BrokLayout.keepBeside) }
  /// Esc in an empty composer beside: the keyboard goes back to the page, and a peek ends.
  static func escapeSide() {
    endPeek()
    returnFocusToPage()
  }
  private static func returnFocusToPage() {
    if let browser { TaskPanelFocus.returnToPage(browser) }
  }
  static func endPeek() {
    if BrokSurface.main.peek { apply(BrokLayout.endPeek) }
  }
  /// Carries out one placement change. `besideOn == nil` never writes the saved choice.
  static func apply(_ move: BrokMove) {
    let surface = BrokSurface.main
    switch move.target {
    case .stay: break
    case .full: home()
    case .back: if let back = returnSection, let browser { browser.section = back }
    }
    if let on = move.besideOn { RelayOrchestrator.setSetting(on, forKey: RelayController.columnKey) }
    if let peek = move.peek, surface.peek != peek { surface.peek = peek }
  }

  /// A chat row, a notification, a card's Open: the rule per kind.
  static func open(threadID id: String) {
    guard let agent, let browser else { return }
    if let relay = RelayOrchestrator.shared {
      if relay.isChild(id) {
        openTask(id)
        return
      }
      if id == relay.threadID || (agent.openThreadItem(id).map(agent.isBrokChat) ?? relay.knownThreadIDs.contains(id)) {
        // Its one conversation (or another assistant's) shows as the chat; an earlier chat of
        // Brok's opens to read.
        BrokSurface.main.view = relay.resumeChat(id) ? .chat : .pastChat(id)
        reveal()
        BrokSurface.main.requestFocus()
        return
      }
    }
    guard let item = agent.openThreadItem(id) else { return }
    direct { agent.openConversation(item) }
    if browser.section != ShellSection.thread { browser.section = ShellSection.thread }
  }

  /// A task Brok started: its view in the Brok surface, where Brok is (beside, a peek when
  /// hidden, full with no room). The main view stays as it was, and AgentModel's current chat is
  /// never touched, so a task tab and this view can show at once.
  static func openTask(_ id: String) {
    // A deleted task's chat has nothing to show.
    if let agent, !BrokTray.shared.exists(id, agent: agent) { return }
    BrokSurface.main.view = .task(id)
    reveal()
  }
  /// Back from a task's view to Brok's own chat (“‹ Brok”, Show on the waiting line).
  static func backToChat() {
    BrokSurface.main.view = .chat
    BrokSurface.main.requestFocus()
  }
}
