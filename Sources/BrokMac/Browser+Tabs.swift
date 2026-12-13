import Network
import os
import BrokKit
import BrokHarness
import SwiftUI
import WebKit

// A browser tab (its WebKit view, navigation and UI delegates), and how BrowserModel attaches,
// opens, orders, closes and keeps tabs.
@MainActor
final class BrowserTab: NSObject, ObservableObject, Identifiable, WKNavigationDelegate, WKUIDelegate
{
  let id = UUID().uuidString
  /// Replaced by an empty view when the page is discarded (`discardPage`).
  @Published private(set) var web: WKWebView
  let privateMode: Bool
  /// The agent task that opened this tab; nil once it is the user's (see `takeOver`).
  var owner: String?
  /// Set when the user took this tab over from an agent, e.g. "Taken over from Codex · isolated".
  var takenFrom: String?
  /// Who worked in this tab before it became the user's (status bar, banner, Open task).
  var agentMark: TabAgentMark?
  let ext = TabExtras()
  @Published var sleeping = false
  var sleepingAddress: String?
  /// The back and forward list and scroll position of the page a sleeping tab dropped.
  var sleepingState: Any?
  /// The page refused a close (unsaved work), so the tab stays awake until it is next opened.
  var keepsAwake = false
  /// Set from `wake` until the restored page has loaded; see the form check in `decidePolicyFor`.
  var wakingAddress: String?
  /// The page, or a frame in it, is the answer to a sent form. It cannot be fetched again, so
  /// the tab does not sleep by itself, and `unload` does not keep its history.
  var formResult = false
  var formPending = false
  /// Forms a frame sent that have no answer yet. An answer at the same address is a form result;
  /// a redirect answers at another address, and that page can be fetched again.
  var frameForms = Set<URL>()
  /// What a sleeping tab had in sessionStorage and `window.name`, as the script that puts it
  /// back (`wake`). WebKit keeps both with the web view, which sleep replaces.
  var sleepingStorage: String?
  var wakeScript: String?
  var openerID: String?
  /// The tab whose script opened this one with `window.open`, as a sign-in button does. The two
  /// pages talk through `window.opener`, so neither sleeps while both are open.
  weak var opener: BrowserTab?
  /// WebKit made this page for another page (a popup or a link with target=_blank).
  let openedByPage: Bool
  /// A script opened this page with `window.open` (a sign-in window). Only such a page can close
  /// its tab with `window.close()`. WebKit also lets a page close a tab that has one history
  /// entry, such as a meeting link with target=_blank from a calendar: that tab is the user's.
  var openedByScript = false
  /// Set on View Source tabs: their text is another page's raw markup, so agents never read it
  /// (not as page context, not as a shared tab).
  var isSourceView = false
  /// Never shown to an agent: a source view, or a page on a site the person set to Never.
  var hiddenFromAgents: Bool { isSourceView || SiteRules.rule(for: sleepingAddress ?? address) == .never }
  var sleepingTitle = ""
  var lastActive = Date()
  @Published var title = "New tab"
  @Published var address = ""
  /// Bumped when the top frame navigates, or when the frame holding an approved element does.
  var pageVersion = "0"
  /// Sub-frames that hold an element a person approved. Other frames do not move `pageVersion`.
  var approvalFrames: [WKFrameInfo] = []
  private static let frameLog = Logger(subsystem: "com.brokbot", category: "page")
  /// Link clicks, form submits, redirects, loads and in-app route changes each take a new version.
  func noteNavigation(because reason: String) {
    pageVersion = PageVersion.advance(pageVersion, because: reason)
  }
  /// Remember the frame that holds the element just approved. The top frame is already watched.
  func noteApprovedElement(_ frame: WKFrameInfo?) {
    guard let frame, !frame.isMainFrame else { return }
    if approvalFrames.contains(where: { $0 === frame }) { return }
    approvalFrames.append(frame)
  }
  /// A main-frame navigation, or a navigation of a watched frame, makes the yes stale.
  /// Every other frame is logged and leaves the yes in place.
  func noteFrameChange(_ frame: WKFrameInfo?, because reason: String, url: String = "", blankChild: Bool = false) {
    let main = frame?.isMainFrame == true
    let holds = frame.map { item in
      approvalFrames.contains { $0 === item || $0.isEqual(item) }
    } ?? false
    let decision = FrameBump.decide(mainFrame: main, holdsApprovedElement: holds, blankChild: blankChild)
    if decision.bumps {
      if main { approvalFrames.removeAll() }
      noteNavigation(because: reason)
    } else if decision.logged {
      Self.frameLog.info("Frame navigation left the approval in place: \(url, privacy: .public)")
    }
  }
  private func navigationReason(_ type: WKNavigationType) -> String {
    switch type {
    case .linkActivated: return "link"
    case .formSubmitted, .formResubmitted: return "form"
    case .backForward: return "history"
    case .reload: return "reload"
    case .other: return "navigation"
    @unknown default: return "navigation"
    }
  }
  @Published var loading = false
  @Published var error: String?
  /// Where the agent is about to act, in the web view's coordinates; nil when the pointer is
  /// hidden. `agentPointerPulse` rings once per action (AgentPointer in Views.swift).
  @Published var agentPointer: CGPoint?
  @Published var agentPointerPulse = 0
  private var agentPointerHide: Task<Void, Never>?
  /// Glides the pointer to `point` (600 ms), rings, and hides it 2.5 s after the last action.
  func pointAgent(at point: CGPoint) async {
    // A tab that is not on screen has no one to follow the pointer, so it acts at once.
    guard let shown = web.window, !PageAX.isHost(shown) else { return }
    if agentPointer == nil {
      agentPointer = CGPoint(x: point.x + 160, y: point.y + 120)
      try? await Task.sleep(nanoseconds: 30_000_000)
    }
    agentPointer = point
    // Under Reduce Motion the pointer jumps there; a short pause still shows the spot.
    let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    try? await Task.sleep(nanoseconds: reduce ? 150_000_000 : 650_000_000)
    agentPointerPulse += 1
    agentPointerHide?.cancel()
    agentPointerHide = Task { [weak self] in
      try? await Task.sleep(nanoseconds: 2_500_000_000)
      if !Task.isCancelled { self?.agentPointer = nil }
    }
  }
  var onVisit: ((BrowserTab, String) -> Void)?
  /// A page opened a popup: the new tab, whether it comes to the front, and the URL it was
  /// created for (the navigation has not started, so the tab's own address is not set yet).
  var onPopup: ((BrowserTab, Bool, URL?) -> Void)?
  /// A Shift-hovered link: Brok previews it in a split's other pane, when one is open.
  var onPreviewLink: ((URL) -> Void)?
  /// A step the person took while recording this tab (Show me once): PageKit's JSON, main frame only.
  var onUserStep: ((String) -> Void)?
  /// A window the page wanted to open too long after the person's last input (PopupPolicy).
  var onBlockedPopup: ((URL) -> Void)?
  /// The person's last click or activation key in this tab (BrowserModel's input monitor), until a
  /// window opens on it. An agent's clicks are page events and never set it.
  var lastInput: Date?
  /// A popup closed itself (`window.close()`), for example at the end of a sign-in.
  var onClose: ((BrowserTab) -> Void)?
  /// True while a live agent task drives this tab (also the user's own tab, in a page task).
  var inTask: (() -> Bool)?
  /// The addresses an outside agent's tab may load (OutsideAgents); nil allows every address.
  var allowsNavigation: ((URL) -> Bool)?
  /// Sites turned off for the assistant whose task drives this tab (AssistantScope): refused like
  /// the person's Never rules, before anything loads.
  var assistantBlocks: ((URL) -> Bool)?
  /// The address of a load refused by a Never site rule while an agent drove this tab; the next
  /// read reports it (`BrowserModel.checkSiteRule`).
  var ruleBlocked: String?
  /// That refused load was on a site turned off for the tab's assistant, not the person's rule.
  var ruleBlockedByAssistant = false
  /// Main-actor only, except the read in `deinit`, when nothing else can reach it.
  nonisolated(unsafe) var darkObserver: NSObjectProtocol?
  var frames: [String: WKFrameInfo] = [:]
  /// The page's open network requests, for `settle`.
  let network = NetworkWatch()
  /// False from the start of a navigation until its new document commits, so `settle` does not
  /// read the old page's state as the new one's.
  var documentCommitted = true
  private var observations: [NSKeyValueObservation] = []
  static let world = WKContentWorld.world(name: "BrokPageReader")
  /// PageKit.js, read once. Without it agents cannot read pages, but tabs still browse.
  static let pageKit: String = {
    guard let url = Bundle.assets.url(forResource: "PageKit", withExtension: "js"),
      let source = try? String(contentsOf: url)
    else {
      FileHandle.standardError.write(
        Data("Brok: PageKit.js is missing from the app; agents cannot read pages.\n".utf8))
      return ""
    }
    return SensitiveFields.script(source)
  }()
  /// PageNav.js, read once. It wraps history at document start in the page world, in every frame.
  static let pageNav: String = {
    guard let url = Bundle.assets.url(forResource: "PageNav", withExtension: "js"),
      let source = try? String(contentsOf: url)
    else {
      FileHandle.standardError.write(
        Data("Brok: PageNav.js is missing from the app; route changes can keep an old approval.\n".utf8))
      return ""
    }
    return source
  }()
  /// "Version/<installed Safari> Safari/605.1.15", read once from Safari's Info.plist.
  static let safariAgentSuffix: String = {
    let plist = "/Applications/Safari.app/Contents/Info.plist"
    let version = (NSDictionary(contentsOfFile: plist)?["CFBundleShortVersionString"] as? String)
    return UserAgent.safariSuffix(version: version)
  }()
  /// `openedWith` is the configuration WebKit gives for a popup (`createWebViewWith`). The page
  /// must be made with it: it links the popup to its opener and keeps the opener's data store.
  init(
    privateMode: Bool = false, owner: String? = nil, store: WKWebsiteDataStore? = nil,
    openedWith: WKWebViewConfiguration? = nil
  ) {
    self.privateMode = privateMode
    self.owner = owner
    openedByPage = openedWith != nil
    let config = openedWith ?? WKWebViewConfiguration()
    if openedWith != nil {
      // WebKit's copy shares the opener's script controller, which already has this tab's
      // message handlers; adding them again raises an exception. The popup gets its own.
      config.userContentController = WKUserContentController()
    } else {
      config.websiteDataStore =
        store ?? (privateMode ? .nonPersistent() : StressDriver.store ?? .default())
    }
    // Read as the installed Safari: without the Version/Safari tail, Google and others serve
    // their basic pages to "an old browser".
    config.applicationNameForUserAgent = BrowserTab.safariAgentSuffix
    // Every window a page opens reaches createWebViewWith, which decides (PopupPolicy). With
    // this off, WebKit drops a sign-in window opened after a network step without a word.
    config.preferences.javaScriptCanOpenWindowsAutomatically = true
    BrowserMedia.configure(config)
    config.userContentController.addUserScript(
      WKUserScript(
        source: Self.pageNav, injectionTime: .atDocumentStart, forMainFrameOnly: false))
    config.userContentController.addUserScript(
      WKUserScript(
        source: Self.pageKit, injectionTime: .atDocumentEnd, forMainFrameOnly: false,
        in: Self.world))
    config.userContentController.addUserScript(PagePointer.userScript)
    config.userContentController.addUserScript(
      WKUserScript(
        source: Self.draftWatch, injectionTime: .atDocumentStart, forMainFrameOnly: false,
        in: Self.world))
    config.userContentController.addUserScript(
      WKUserScript(
        source: Self.baseShim(denyNotifications: privateMode || owner != nil),
        injectionTime: .atDocumentStart, forMainFrameOnly: false))
    // Agent tabs dial through a connect proxy when one is set (the verification harness sets one).
    // A user tab never does. The default store is the user's: writing the proxy onto it would
    // steer their tabs.
    if let proxy = ConnectProxy.webKitConfiguration(),
      AgentTabGate.maySetProxy(
        owner: owner,
        openedWith: openedWith != nil,
        defaultStore: config.websiteDataStore === WKWebsiteDataStore.default()
      )
    {
      config.websiteDataStore.proxyConfigurations = [proxy]
    }
    web = WKWebView(frame: CGRect(x: 0, y: 0, width: 1000, height: 750), configuration: config)
    super.init()
    let bridge = FrameBridge(tab: self)
    config.userContentController.add(bridge, contentWorld: Self.world, name: "brokFrame")
    config.userContentController.add(PageNavBridge(tab: self), name: "brokNav")
    PasswordCapture.install(on: self, controller: config.userContentController)
    SiteFeatureBridge.install(on: self, controller: config.userContentController)
    ConsoleWatch.install(on: self, controller: config.userContentController)
    PageToolRegistry.install(on: self, controller: config.userContentController)
    wire()
    darkObserver = NotificationCenter.default.addObserver(
      forName: NSNotification.Name("BrokDarkPagesChanged"), object: nil, queue: .main
    ) { [weak self] _ in Task { @MainActor in await self?.applyDarkPage() } }
  }
  /// Binds the tab to its current web view; runs again when `discardPage` replaces the view.
  private func wire() {
    ext.bind(web)
    ContentBlocking.shared.attach(web)
    network.attach(web)
    // Match Safari's two-finger trackpad swipe for the current tab's back/forward history.
    web.allowsBackForwardNavigationGestures = true
    web.navigationDelegate = self
    web.uiDelegate = self
    // The page follows the app's appearance (prefers-color-scheme) through the window.
    web.underPageBackgroundColor = Palette.dynamic(\.background)
    observations = [
      web.observe(\.isLoading, options: [.new]) { [weak self] w, _ in
        Task { @MainActor in self?.refreshLoading(from: w) }
      },
      web.observe(\.title, options: [.new]) { [weak self] w, _ in
        Task { @MainActor in self?.refreshTitle(from: w) }
      },
      web.observe(\.url, options: [.new]) { [weak self] w, _ in
        Task { @MainActor in self?.refreshAddress(from: w) }
      },
    ]
  }
  // KVO deliveries can already be queued when discardPage replaces the view. Only the
  // current page may update tab chrome; equal values need no SwiftUI invalidation.
  func refreshLoading(from page: WKWebView) {
    guard web === page, loading != page.isLoading else { return }
    loading = page.isLoading
  }
  func refreshTitle(from page: WKWebView) {
    guard web === page, !sleeping else { return }
    let value = page.title ?? "New tab"
    if title != value { title = value }
  }
  func refreshAddress(from page: WKWebView) {
    guard web === page, !sleeping else { return }
    let shown = Self.visibleAddress(page.url)
    // A failed pre-commit load keeps its attempted address for retry and session restore.
    if shown.isEmpty, error != nil { return }
    if address != shown { address = shown }
  }
  /// Ends the page and its WebKit process now. The tab keeps an empty web view, which has no
  /// process until something loads in it. A window that is not on screen holds the views of a
  /// closed tab until it next draws, so the page cannot wait for the tab to be freed.
  func discardPage() {
    PageAX.release(self)
    endWake()
    web.closeAllMediaPresentations(completionHandler: nil)
    web.stopLoading()
    web.navigationDelegate = nil
    web.uiDelegate = nil
    (web.superview as? WebHostContainer)?.detach()
    frames.removeAll()
    loading = false
    web = WKWebView(frame: web.frame, configuration: web.configuration)
    wire()
  }
  func navigate(_ value: String) throws {
    let u = try BrowserPolicy.url(value)
    error = nil
    ruleBlocked = nil
    address = u.absoluteString
    approvalFrames.removeAll()
    noteNavigation(because: "load")
    // WebKit reports the start a moment later; until then the old document would read as ready.
    // A new fragment on the same page stays in the document and never commits, so it is left out.
    let base = { (url: URL?) in url?.absoluteString.split(separator: "#", maxSplits: 1).first }
    if !(u.fragment != nil && base(u) == base(web.url)) { documentCommitted = false }
    web.load(URLRequest(url: u))
  }
  func navigationFailed(_ error: Error) {
    let ns = error as NSError
    loading = false
    // No new document is coming; the one shown is the one to read. A cancel can come from a newer
    // navigation that is already loading; that one still commits.
    if ns.code != NSURLErrorCancelled || !web.isLoading { documentCommitted = true }
    // WebKit cancels its cache lookup for a form result before it asks to send the form again.
    if ns.code != NSURLErrorCancelled { endWake() }
    let failing = ns.userInfo[NSURLErrorFailingURLErrorKey] as? URL ?? web.url
    guard let page = ErrorCopy.page(domain: ns.domain, code: ns.code, host: failing?.host) else {
      return
    }
    self.error = page.detail
    // The blank page can arrive before the failure does.
    if address.isEmpty, let tried = failing.map(Self.visibleAddress), !tried.isEmpty {
      address = tried
    }
    // The error page replaces the old page; its console errors no longer belong to it.
    ConsoleWatchStore.shared.reset(id)
    ext.showError(page, url: failing)
  }
  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    guard web === webView else { return }
    navigationFailed(error)
  }
  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: Error
  ) {
    guard web === webView else { return }
    navigationFailed(error)
  }
  func webView(
    _ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!
  ) {
    guard web === webView else { return }
    approvalFrames.removeAll()
    noteNavigation(because: "redirect")
  }
  func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
    guard web === webView else { return }
    documentCommitted = false
    frames.removeAll()
    // The site icon shows from the cache, or is requested, while the page is still loading.
    FaviconStore.shared.navigationStarted(self, url: webView.url)
  }
  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    guard web === webView else { return }
    endWake()
    guard !sleeping else { return }
    Task {
      guard self.web === webView, !sleeping else { return }
      await applyDarkPage()
      guard self.web === webView, !sleeping else { return }
      let captured = await ComposerContext.capture(self)
      guard self.web === webView, !sleeping else { return }
      if !captured.unavailable { onVisit?(self, captured.sensitive ? "" : captured.text) }
      await FaviconStore.shared.refresh(self)
    }
  }
  func webView(
    _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
  ) {
    // An inline frame (`srcdoc`) is part of its page, not another address. Without this its
    // document was cancelled and the frame stayed empty.
    guard let u = navigationAction.request.url,
      (try? BrowserPolicy.url(u.absoluteString)) != nil || u.absoluteString == "about:blank"
        || (u.absoluteString == "about:srcdoc" && navigationAction.targetFrame?.isMainFrame == false)
    else {
      noCommit(navigationAction.targetFrame)
      decisionHandler(.cancel)
      return
    }
    // A redirect or a link out of an outside agent's sites does not load.
    if navigationAction.targetFrame?.isMainFrame != false, let allows = allowsNavigation, !allows(u),
      u.absoluteString != "about:blank"
    {
      noCommit(navigationAction.targetFrame)
      decisionHandler(.cancel)
      return
    }
    // A tab an agent drives never loads a site the person set to Never, a redirect or a frame
    // included. Only a main-frame load is reported; a refused frame stays empty.
    if owner != nil || inTask?() == true,
      SiteRules.rule(for: u.absoluteString) == .never || assistantBlocks?(u) == true
    {
      if navigationAction.targetFrame?.isMainFrame != false { ruleBlocked = u.absoluteString; ruleBlockedByAssistant = SiteRules.rule(for: u.absoluteString) != .never }
      noCommit(navigationAction.targetFrame)
      decisionHandler(.cancel)
      return
    }
    // A woken tab restores its history. If a page or a frame in it came from a sent form,
    // WebKit first looks in its cache and then asks to send the form again. Nothing is sent:
    // the tab loads its address instead, and a frame stays empty.
    if let address = wakingAddress, navigationAction.navigationType == .formResubmitted {
      decisionHandler(.cancel)
      if navigationAction.targetFrame?.isMainFrame != false {
        wakingAddress = nil
        try? navigate(address)
      }
      return
    }
    let sends = navigationAction.request.httpMethod?.uppercased() == "POST"
    if navigationAction.targetFrame?.isMainFrame == true {
      formPending = sends
    } else if sends, navigationAction.targetFrame != nil, let sent = navigationAction.request.url {
      frameForms.insert(sent)
    }
    // An agent tab's download goes to its task's shelf only while the person allows task downloads.
    let policy: WKNavigationActionPolicy =
      navigationAction.shouldPerformDownload ? (owner == nil || TaskShelf.takes(self) ? .download : .cancel) : .allow
    if policy != .allow { noCommit(navigationAction.targetFrame) }
    if policy == .allow {
      let frame = navigationAction.targetFrame
      let main = frame?.isMainFrame == true
      noteFrameChange(
        frame, because: main ? navigationReason(navigationAction.navigationType) : "frame",
        url: navigationAction.request.url?.absoluteString ?? "")
    }
    decisionHandler(policy)
  }
  /// A main-frame navigation cancelled by policy or turned into a download never commits and may
  /// not report a failure, so the page shown stays the one to read, as in navigationFailed. A
  /// navigation already loading still commits.
  private func noCommit(_ frame: WKFrameInfo?) {
    if frame?.isMainFrame == true, !web.isLoading { documentCommitted = true }
  }
  func webView(
    _ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
    decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void
  ) {
    if !navigationResponse.isForMainFrame, let answered = navigationResponse.response.url,
      frameForms.remove(answered) != nil
    {
      formResult = true
    }
    let policy: WKNavigationResponsePolicy =
      navigationResponse.canShowMIMEType ? .allow : owner == nil || TaskShelf.takes(self) ? .download : .cancel
    // The main frame's answer is a download (or cancelled): its navigation ends without a commit.
    if policy != .allow, navigationResponse.isForMainFrame { documentCommitted = true }
    decisionHandler(policy)
  }
  func webView(
    _ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload
  ) { handOff(download) }
  func webView(
    _ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload
  ) { handOff(download) }
  /// The person's download goes to the Downloads list; an agent tab's to its task's shelf
  /// (TaskShelf), which cancels it unless the person allows task downloads.
  private func handOff(_ download: WKDownload) {
    if let owner { TaskShelf.shared.accept(download, task: owner) } else { DownloadCenter.shared.accept(download) }
  }
  func webView(
    _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
    for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    guard owner == nil, let onPopup else { return nil }
    switch PopupPolicy.decide(sinceInput: lastInput.map { Date().timeIntervalSince($0) }) {
    // One input opens one window: the next one needs a new click.
    case .open: lastInput = nil
    case .offer:
      if let url = navigationAction.request.url, url.scheme == "https" || url.scheme == "http" { onBlockedPopup?(url) }
      return nil
    case .block: return nil
    }
    // The returned page loads the request itself and keeps `window.opener`. Sign-in popups
    // (Apple, Google, Microsoft and others) send their result back through it; with no page
    // returned, `window.open` gives null and the sign-in fails.
    let popup = BrowserTab(privateMode: privateMode, openedWith: configuration)
    if navigationAction.navigationType != .linkActivated {
      popup.opener = self
      popup.openedByScript = true
    }
    let modifiers = navigationAction.modifierFlags
    // Command-click opens in the background; adding Shift keeps the new tab in front.
    onPopup(popup, !modifiers.contains(.command) || modifiers.contains(.shift), navigationAction.request.url)
    return popup.web
  }
  func webViewDidClose(_ webView: WKWebView) {
    guard webView === web, openedByPage, openedByScript else { return }
    // A page that uses the camera or microphone (a call) does not close its own tab.
    guard web.cameraCaptureState == .none, web.microphoneCaptureState == .none else { return }
    onClose?(self)
  }
  /// A page's upload button: the user picks the files in a sheet on the tab's window. A tab that
  /// an agent task owns or drives gets none: an agent's click counts as a user gesture, so it
  /// could open the panel on the user's window (PageKit refuses file inputs to agents too).
  func webView(
    _ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
    initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void
  ) {
    guard owner == nil, inTask?() != true, let window = webView.window else { return completionHandler(nil) }
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = parameters.allowsMultipleSelection
    panel.canChooseDirectories = parameters.allowsDirectories
    panel.canChooseFiles = true
    panel.beginSheetModal(for: window) { completionHandler($0 == .OK ? panel.urls : nil) }
  }
  func webView(
    _ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
    initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
    decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void
  ) {
    let key =
      "\(origin.protocol)://\(origin.host)"
      + (origin.port == 0 || (origin.protocol == "https" && origin.port == 443)
        || (origin.protocol == "http" && origin.port == 80) ? "" : ":\(origin.port)")
    decisionHandler(
      owner == nil && UserDefaults.standard.string(forKey: "brok.media." + key) == "ask"
        ? .prompt : .deny)
  }
  func applyDarkPage() async {
    guard !sleeping, web.url != nil,
      let path = Bundle.assets.url(forResource: "DarkPages", withExtension: "js"),
      let source = try? String(contentsOf: path)
    else { return }
    let setting = UserDefaults.standard.object(forKey: "brok.darkPages") as? Bool ?? true
    // Darken light webpages applies only while Brok itself is dark.
    let enabled = AppearanceController.shared.scheme.darkensPages(setting: setting)
    _ = try? await script(source + "\nglobalThis.__brokDarkPages(\(enabled ? "true":"false"));")
  }
  deinit { if let darkObserver { NotificationCenter.default.removeObserver(darkObserver) } }
  func script(_ source: String, frame: WKFrameInfo? = nil) async throws -> Any {
    // A sleeping tab has no page, and a script would start a WebKit process for its empty view.
    guard !sleeping else { throw BrokError.invalid("This tab is asleep.") }
    // The page's value is plain JSON-like Foundation data, read only by this caller.
    return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<TaskHandoff<Any>, Error>) in
      web.evaluateJavaScript(source, in: frame, in: Self.world) { result in
        switch result {
        case .success(let value): continuation.resume(returning: TaskHandoff(value))
        case .failure(let error):
          let detail = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String
          continuation.resume(throwing: BrokError.invalid(detail ?? error.localizedDescription))
        }
      }
    }.value
  }
}

extension BrowserModel {
  func attach(_ tab: BrowserTab) {
    tab.onVisit = { [weak self] tab, text in
      guard let self else { return }
      self.persist()
      // A page that finished loading may now join a tab group (ReferenceShell).
      NotificationCenter.default.post(name: Notification.Name("BrokTabVisited"), object: nil)
      KeptPassages.shared.restore(in: tab, marks: self.marks)
      guard self.historyEnabled, !tab.privateMode, tab.owner == nil, !tab.address.isEmpty else {
        return
      }
      guard !BrowserTab.hostIsExcluded(URL(string: tab.address)?.host) else { return }
      if VisitFolding.target(url: tab.address, in: self.visits) != nil { return }
      let visit = Visit(url: tab.address, title: tab.title, text: text)
      do {
        try self.library.append(visit, to: "history/\(Library.day).jsonl")
        self.visits.insert(visit, at: 0)
        // Indexed for search by meaning now, off the main thread, so a search only searches.
        // Fixture runs leave the index to the searches they make.
        if !(RunMode.automated || RunMode.stress) {
          let root = self.library.root
          Task.detached(priority: .background) { try? await SemanticSearchService.shared.index([visit], library: root) }
        }
        self.scheduleTimeline()
      } catch { self.notice = error.localizedDescription }
    }
    tab.inTask = { [weak self, weak tab] in
      guard let self, let tab else { return false }
      return self.tasks.values.contains { $0.tabs.contains { $0 === tab } }
    }
    tab.onPopup = { [weak self, weak tab] popup, select, requested in
      guard let self else { return }
      // A popup from a private tab is private and uses its opener's store. It does not join
      // the opener's tab group.
      if popup.privateMode {
        PrivateStorePool.shared.register(
          tabID: popup.id, store: popup.web.configuration.websiteDataStore)
      } else {
        popup.openerID = tab?.id
      }
      self.attach(popup)
      self.tabs.append(popup)
      // Air traffic control: a link a project claims still opens — just in the background,
      // so the page being read keeps its place — with the project one tap away.
      if select, let project = AirTraffic.route(url: requested ?? popup.web.url, projects: self.projects) {
        ToastCenter.shared.show(
          "Routed: \(AirTraffic.normalize(requested?.host ?? popup.web.url?.host) ?? "this site") belongs to \(project.name).",
          actionTitle: "Show project"
        ) { [weak self] in self?.section = "projects" }
      } else if select {
        self.show(popup)
      }
      self.persist()
    }
    // ⇧-hover a link and the split's other pane previews it; without a split nothing happens
    // (a stray Shift while reading must never move the page).
    tab.onPreviewLink = { [weak self] url in
      guard let self, let companion = self.splitCompanion, companion.web.url != url else { return }
      companion.web.load(URLRequest(url: url))
    }
    tab.onBlockedPopup = { [weak self] url in
      // Offered, not opened: a click on Open sends it to your browser (without `window.opener`).
      _ = ToastCenter.shared.show(
        "\(url.host ?? "This page") wanted to open a window.", actionTitle: "Open"
      ) { [weak self] in
        self?.openInDefaultBrowser(url.absoluteString)
      }
    }
    tab.onClose = { [weak self] popup in
      guard let self else { return }
      // A sign-in popup closes itself when it is done: its opener comes back into view.
      let back = self.selected == popup.id ? popup.opener : nil
      self.close(popup, remember: false)
      if let back, self.tabs.contains(where: { $0 === back }) { self.show(back) }
    }
  }
  @discardableResult func newTab(
    _ address: String = "", select: Bool = true, privateMode: Bool = false
  ) -> BrowserTab {
    let store = privateMode ? PrivateStorePool.shared.mainWindowStore() : nil
    let tab = BrowserTab(privateMode: privateMode, store: store)
    if let store { PrivateStorePool.shared.register(tabID: tab.id, store: store) }
    attach(tab)
    tabs.append(tab)
    if select {
      selected = tab.id
      section = address.isEmpty ? ShellSection.start : ShellSection.browser
    }
    if !address.isEmpty {
      do { try tab.navigate(address) } catch { notice = error.localizedDescription }
    }
    persist()
    return tab
  }
  /// Puts the tabs in `order` (tab ids); tabs it does not name keep their order after it.
  func arrangeTabs(_ order: [String]) {
    let byID = Dictionary(tabs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let named = Set(order)
    let next = order.compactMap { byID[$0] } + tabs.filter { !named.contains($0.id) }
    guard next.map(\.id) != tabs.map(\.id) else { return }
    tabs = next
    persist()
  }
  /// Moves one tab next to another (sidebar drag-to-reorder). Returns false when nothing moved.
  @discardableResult
  func moveTab(_ id: String, to targetID: String, after: Bool) -> Bool {
    guard id != targetID, let source = tabs.firstIndex(where: { $0.id == id }),
      tabs.contains(where: { $0.id == targetID })
    else { return false }
    let tab = tabs.remove(at: source)
    guard let target = tabs.firstIndex(where: { $0.id == targetID }) else {
      tabs.insert(tab, at: source)
      return false
    }
    tabs.insert(tab, at: after ? target + 1 : target)
    persist()
    return true
  }
  func close(_ tab: BrowserTab, remember: Bool = true) {
    // Agent tabs are the agent's browsing, not the user's: never recorded.
    if remember && !tab.privateMode && tab.owner == nil && !tab.address.isEmpty {
      recentlyClosed.append(tab.address)
      recentlyClosed = Array(recentlyClosed.suffix(20))
    }
    tab.discardPage()
    let index = tabs.firstIndex { $0.id == tab.id }
    tabs.removeAll { $0.id == tab.id }
    KeptPassages.shared.forget(tab.id)
    if tab.privateMode && tab.owner == nil { PrivateStorePool.shared.release(tabID: tab.id) }
    // A tab taken over from a task with sign-ins may be the last to use that task's store.
    taskStores.release()
    if selected == tab.id {
      // The neighbour takes its place. The view moves only if this page was the one on screen:
      // closing a page's row from a task chat or History leaves you there.
      let next = index.flatMap({ tabs.indices.contains($0) ? tabs[$0] : nil }) ?? tabs.last
      selected = next?.id
      if [ShellSection.browser, ShellSection.start].contains(section) {
        if let next { show(next) } else { section = ShellSection.brok }
      }
    }
    persist()
  }
  func keepPage() {
    guard let tab = active else { return }
    guard !tab.privateMode else {
      notice = "Private tabs are never saved to your library."
      return
    }
    Task {
      do {
        let (selection, anchor) = await KeptPassages.shared.capture(in: tab)
        var mark = Mark(title: tab.title, url: tab.address, quote: selection)
        mark.anchor = anchor
        marks.insert(mark, at: 0)
        try library.save(marks, to: "marks/saved.json")
        KeptPassages.shared.restore(in: tab, marks: marks)
        notice =
          selection.isEmpty ? "Page saved to your library." : "Passage saved to your library."
      } catch { notice = error.localizedDescription }
    }
  }
}
