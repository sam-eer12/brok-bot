import AppKit
import BrokKit
import Foundation

/// Setup's "Control your apps": macOS asks once per app before Brok may script it (Privacy &
/// Security › Automation). This puts every one of those questions to the person at once, during
/// setup, instead of one by one in the middle of tasks. An app that is not open opens hidden for
/// its question and closes again; macOS does all the asking and Brok never changes the answers.
@MainActor enum EverydayAppsAccess {
  /// The apps Brok's own tools script, in the order macOS asks about them.
  nonisolated static let bundleIDs = [
    "com.apple.systemevents", "com.apple.finder", "com.apple.Safari", "com.google.Chrome",
    "com.apple.Notes", "com.apple.mail", "com.apple.MobileSMS",
  ]
  /// Each app's last answer ("allowed" or "denied"), kept because macOS cannot say for an app
  /// that is closed.
  static let answersKey = "brok.onboarding.appsAnswers"
  /// How long a hidden app has to open before its question is skipped.
  static let launchWait: Duration = .seconds(10)

  /// The apps above that this Mac has.
  static var installed: [String] {
    bundleIDs.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
  }

  /// Denied when any app's answer is no, granted once every installed app answered yes. macOS's
  /// live answer counts when it has one; a closed app's kept answer counts otherwise.
  static var state: MacAccess.State {
    let kept = UserDefaults.standard.dictionary(forKey: answersKey) as? [String: String] ?? [:]
    let answers: [AutomationState?] = installed.map { id in
      MacAccess.automationState(bundleID: id) ?? kept[id].flatMap { $0 == "allowed" ? .allowed : $0 == "denied" ? .denied : nil }
    }
    if answers.contains(.denied) { return .denied }
    return answers.allSatisfy { $0 == .allowed } ? .granted : .unknown
  }

  /// Asks macOS about each installed app in turn, keeping each answer. Each question waits for
  /// the person's answer; an app that would not open stays unasked, so the row stays open.
  static func askAll() async {
    var kept = UserDefaults.standard.dictionary(forKey: answersKey) as? [String: String] ?? [:]
    for bundleID in installed {
      guard let answer = await ask(bundleID) else { continue }
      kept[bundleID] = answer == .allowed ? "allowed" : "denied"
    }
    UserDefaults.standard.set(kept, forKey: answersKey)
  }

  /// Requests only the Messages grant from the bridge settings. Leave Messages running so
  /// the setup can keep reading macOS's live permission answer.
  static func askMessages() async -> AutomationState? {
    await askMessagesWithDiagnostic().state
  }

  /// Requests Messages Automation permission and reports a user-facing reason when macOS cannot answer.
  static func askMessagesWithDiagnostic() async -> (state: AutomationState?, error: String?) {
    let bundleID = Connection.messages.bundleID
    let wasRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    if !wasRunning {
      let launched = await openHidden(bundleID)
      let nowRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
      if !launched && !nowRunning {
        return (nil, "Brok couldn't open Messages to ask macOS for permission. Open Messages, then try again.")
      }
    }
    let status = await askMacOSWithRetry(bundleID)
    switch status {
    case noErr: return (.allowed, nil)
    case OSStatus(errAEEventNotPermitted): return (.denied, nil)
    case OSStatus(procNotFound):
      return (nil, "Messages wasn't ready to accept macOS's permission check yet. Open Messages, then click Allow Messages Automation again.")
    default:
      return (nil, "macOS couldn't check Messages Automation (code \(status)). Open Messages and try again, or check System Settings › Privacy & Security › Automation.")
    }
  }

  /// Retries briefly on `procNotFound` while a freshly launched app registers its AppleEvent handler.
  private static func askMacOSWithRetry(_ bundleID: String) async -> OSStatus {
    var status: OSStatus = OSStatus(procNotFound)
    for attempt in 0..<12 {
      status = await Task.detached { askMacOS(bundleID) }.value
      if status != OSStatus(procNotFound) { return status }
      if attempt < 11 { try? await Task.sleep(for: .milliseconds(250)) }
    }
    return status
  }

  /// macOS's answer for one app, or nil when it could not be asked.
  private static func ask(_ bundleID: String, leaveOpen: Bool = false) async -> AutomationState? {
    let wasRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    if !wasRunning {
      guard await openHidden(bundleID) else { return nil }
    }
    // Blocks until the person answers macOS's question, so it runs off the main thread.
    let status = await askMacOSWithRetry(bundleID)
    if !wasRunning && !leaveOpen {
      NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).forEach { $0.terminate() }
    }
    switch status {
    case noErr: return .allowed
    case OSStatus(errAEEventNotPermitted): return .denied
    default: return nil
    }
  }

  private static func openHidden(_ bundleID: String) async -> Bool {
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return false }
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = false
    configuration.hides = true
    configuration.addsToRecentItems = false
    guard (try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)) != nil else { return false }
    let deadline = ContinuousClock.now + launchWait
    while ContinuousClock.now < deadline {
      if NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.isFinishedLaunching == true { return true }
      try? await Task.sleep(for: .milliseconds(200))
    }
    return false
  }

  /// macOS's own question for one app: nothing is sent to it.
  nonisolated private static func askMacOS(_ bundleID: String) -> OSStatus {
    let descriptor = NSAppleEventDescriptor(bundleIdentifier: bundleID)
    return withExtendedLifetime(descriptor) {
      guard let address = descriptor.aeDesc else { return OSStatus(procNotFound) }
      return AEDeterminePermissionToAutomateTarget(address, typeWildCard, typeWildCard, true)
    }
  }
}
