import AppKit
import BrokKit
import CryptoKit
import Sparkle
import SwiftUI

/// Downloads a GitHub Release archive with strict HTTPS + GitHub host redirect validation and
/// smooth progress callbacks, moving the downloaded file into `destinationURL` before Apple's
/// temporary download file is removed.
private final class GitHubReleaseDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
  private let destinationURL: URL
  private let onProgress: @Sendable (Double?) -> Void
  private let lock = NSLock()
  private var continuation: CheckedContinuation<Void, Error>?
  private var lastReportedPercent = -1
  private var session: URLSession?
  private var task: URLSessionDownloadTask?

  init(destinationURL: URL, onProgress: @escaping @Sendable (Double?) -> Void) {
    self.destinationURL = destinationURL
    self.onProgress = onProgress
  }

  func download(from url: URL) async throws {
    let config = EphemeralHTTP.configuration(resourceTimeout: 600)
    let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    var request = URLRequest(url: url, timeoutInterval: 60)
    request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
    request.setValue("BrokBot/\(Updates.shortVersion)", forHTTPHeaderField: "User-Agent")
    let downloadTask = session.downloadTask(with: request)
    lock.withLock {
      self.session = session
      self.task = downloadTask
    }

    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
        lock.withLock { self.continuation = cont }
        downloadTask.resume()
      }
    } onCancel: { [weak self] in
      self?.cancel()
    }
  }

  func cancel() {
    let (s, t) = lock.withLock { (session, task) }
    t?.cancel()
    s?.invalidateAndCancel()
  }

  private func finish(_ result: Result<Void, Error>) {
    let (cont, s) = lock.withLock { () -> (CheckedContinuation<Void, Error>?, URLSession?) in
      let c = continuation
      continuation = nil
      let sess = session
      session = nil
      task = nil
      return (c, sess)
    }
    s?.finishTasksAndInvalidate()
    cont?.resume(with: result)
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
  ) {
    guard let url = request.url, BrokUpdateFeedParser.isAllowedGitHubDownloadURL(url) else {
      completionHandler(nil)
      return
    }
    completionHandler(request)
  }

  func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask,
    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
  ) {
    guard totalBytesExpectedToWrite > 0 else {
      onProgress(nil)
      return
    }
    let fraction = min(1.0, max(0.0, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)))
    let percent = Int((fraction * 100).rounded())
    let shouldReport = lock.withLock { () -> Bool in
      guard percent != lastReportedPercent else { return false }
      lastReportedPercent = percent
      return true
    }
    if shouldReport { onProgress(fraction) }
  }

  func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL
  ) {
    if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
      finish(.failure(BrokError.invalid("GitHub returned HTTP \(http.statusCode) while downloading the update.")))
      return
    }
    do {
      let fm = FileManager.default
      if fm.fileExists(atPath: destinationURL.path) {
        try fm.removeItem(at: destinationURL)
      }
      try fm.moveItem(at: location, to: destinationURL)
      onProgress(1.0)
      finish(.success(()))
    } catch {
      finish(.failure(error))
    }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    guard let error else { return }
    if (error as NSError).code == NSURLErrorCancelled {
      finish(.failure(CancellationError()))
    } else {
      finish(.failure(error))
    }
  }
}

private final class GitHubChecksumsRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  func urlSession(
    _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
  ) {
    guard let url = request.url, BrokUpdateFeedParser.isAllowedGitHubDownloadURL(url) else {
      completionHandler(nil)
      return
    }
    completionHandler(request)
  }
}

/// App updates: uses Sparkle when a notarized release ships with `SUFeedURL` + `SUPublicEDKey`,
/// and otherwise checks GitHub Releases (`sam-eer12/brok-bot`), downloads the matching macOS
/// archive, verifies its SHA-256 checksum, extracts `Brok.app`, replaces the bundle atomically,
/// and relaunches Brok.
@MainActor final class Updates: NSObject, ObservableObject, SPUUpdaterDelegate {
  static let shared = Updates()

  private static let autoCheckKey = "brok.updates.autoCheck"
  private static let autoInstallKey = "brok.updates.autoInstall"
  private static let lastCheckedKey = "brok.updates.lastCheckedAt"
  private static let autoCheckInterval: TimeInterval = 24 * 60 * 60
  private static let apiSession = EphemeralHTTP.session(resourceTimeout: 20)
  private static let checksumsSession = URLSession(
    configuration: EphemeralHTTP.configuration(resourceTimeout: 20),
    delegate: GitHubChecksumsRedirects(),
    delegateQueue: nil
  )

  private var controller: SPUStandardUpdaterController?
  private var autoCheckTask: Task<Void, Never>?
  private var downloadTask: Task<Void, Never>?
  private var stagedAppURL: URL?
  private var stagingRootURL: URL?

  /// The newer version found and not installed yet. The Update button shows while this is set.
  @Published private(set) var pending: String?
  /// Full GitHub Release metadata for `pending` when using the GitHub Releases updater.
  @Published private(set) var availableRelease: BrokGitHubRelease?
  /// True once a download is verified, extracted, and ready to install on restart.
  @Published private(set) var downloaded = false
  @Published private(set) var checking = false
  @Published private(set) var downloading = false
  @Published private(set) var downloadProgress: Double?
  @Published private(set) var stageText: String?
  @Published private(set) var statusMessage: String?
  @Published private(set) var errorMessage: String?
  @Published private(set) var lastCheckedAt: Date? = UserDefaults.standard.object(forKey: Updates.lastCheckedKey) as? Date

  /// Installs the ready download and relaunches without another window.
  private var installNow: (() -> Void)?
  /// Set just before an install that the Update button or an agent started relaunches Brok,
  /// so the quit that follows asks nothing more: the Update button already asked about running
  /// tasks, and an agent's install request was that agent's own choice. Sparkle's own Install
  /// and Relaunch never sets it, so that quit still asks about running work. Cleared when that
  /// quit is cancelled or the update cycle aborts.
  private(set) var installing = false
  /// The quit that an install started did not go ahead (a download question, say).
  func installCancelled() { installing = false }
  /// How many agent tasks run now. A restart stops them, so the Update button asks first.
  var activeTasks: @MainActor () -> Int = { 0 }

  nonisolated static var shortVersion: String {
    Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
  }

  /// "0.2.1 (166)": the version people read and the build number Sparkle compares.
  static var version: String {
    let short = shortVersion
    guard let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else { return short }
    return "\(short) (\(build))"
  }

  var usesSparkle: Bool { controller != nil }
  var isAvailable: Bool { true }

  /// Called once at launch. Uses Sparkle when `SUFeedURL` + `SUPublicEDKey` are configured;
  /// otherwise schedules quiet daily checks against GitHub Releases (`sam-eer12/brok-bot`).
  func start() {
    if controller == nil,
      Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") is String,
      Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") is String
    {
      controller = SPUStandardUpdaterController(
        startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
      objectWillChange.send()
      return
    }
    scheduleAutoCheck()
  }

  /// Checks for updates. From the menu bar (`interactive: true`) presents native dialogs; from
  /// Settings or agents (`interactive: false`) updates inline status without modal alerts.
  func check(interactive: Bool = true) {
    if let controller {
      controller.checkForUpdates(nil)
      return
    }
    guard !checking else { return }
    Task { @MainActor [weak self] in
      await self?.checkGitHub(interactive: interactive)
    }
  }

  /// The Update button. A download that is ready installs and relaunches at once; when agent
  /// tasks run, it asks first, because the restart stops them. Otherwise starts downloading and
  /// installing the available GitHub release (or opens Sparkle's window).
  func update() {
    if let installNow {
      guard confirmIfTasksRunning() else { return }
      installing = true
      installNow()
      return
    }
    if usesSparkle {
      check(interactive: true)
      return
    }
    if let release = availableRelease {
      downloadAndInstall(release, installImmediately: true)
      return
    }
    check(interactive: true)
  }

  /// An agent's install request: installs the ready download a moment later, so the answer
  /// reaches the agent first. False when no download is ready.
  func installReady() -> Bool {
    guard let installNow else { return false }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
      self?.installing = true
      installNow()
    }
    return true
  }

  /// Starts downloading a pending GitHub release in the background without modal alerts.
  func startDownloadIfPending() -> Bool {
    guard !usesSparkle, let release = availableRelease, !downloaded, !downloading, release.downloadURL != nil else {
      return false
    }
    downloadAndInstall(release, installImmediately: false)
    return true
  }

  func cancelDownload() {
    downloadTask?.cancel()
    downloadTask = nil
    downloading = false
    downloadProgress = nil
    stageText = nil
  }

  /// UI previews only: shows the Update button without hitting the network.
  func previewPending(_ version: String) { pending = version }

  // MARK: - GitHub Releases check, download, verify & install

  private func scheduleAutoCheck() {
    autoCheckTask?.cancel()
    autoCheckTask = nil
    guard !usesSparkle, checksAutomatically, !RunMode.previewing else { return }
    autoCheckTask = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 5_000_000_000)
      while !Task.isCancelled {
        guard let self, !self.usesSparkle, self.checksAutomatically else { return }
        let due: Bool = {
          guard let last = self.lastCheckedAt else { return true }
          return Date().timeIntervalSince(last) >= Self.autoCheckInterval
        }()
        if due && !self.checking && !self.downloading {
          await self.checkGitHub(interactive: false)
        }
        try? await Task.sleep(nanoseconds: 6 * 3600 * 1_000_000_000)
      }
    }
  }

  private func checkGitHub(interactive: Bool) async {
    guard !checking else { return }
    checking = true
    errorMessage = nil
    if !downloading { stageText = "Checking GitHub Releases…" }
    defer {
      checking = false
      if !downloading { stageText = nil }
    }

    do {
      var request = URLRequest(url: BrokUpdateFeedParser.githubReleasesURL, timeoutInterval: 20)
      request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
      request.setValue("BrokBot/\(Self.shortVersion)", forHTTPHeaderField: "User-Agent")
      let (data, response) = try await Self.apiSession.data(for: request)
      guard let http = response as? HTTPURLResponse else {
        throw BrokError.invalid("No response from GitHub Releases.")
      }
      if http.statusCode == 403 || http.statusCode == 429 {
        throw BrokError.invalid("GitHub API rate limit reached. Try again later or check Releases on GitHub.")
      }
      guard (200..<300).contains(http.statusCode) else {
        throw BrokError.invalid("GitHub Releases answered HTTP \(http.statusCode).")
      }

      let releases = try BrokUpdateFeedParser.parseGitHubReleases(data: data)
      let now = Date()
      lastCheckedAt = now
      UserDefaults.standard.set(now, forKey: Self.lastCheckedKey)

      if let newer = BrokUpdateFeedParser.newerRelease(currentVersion: Self.shortVersion, in: releases) {
        if availableRelease?.tagName != newer.tagName {
          cleanupStagedUpdate()
        }
        availableRelease = newer
        pending = newer.version.description
        statusMessage = "Brok \(newer.version.description) is available."

        if interactive {
          presentUpdateAvailableAlert(newer)
        } else if installsAutomatically && !downloaded && !downloading && newer.downloadURL != nil {
          downloadAndInstall(newer, installImmediately: false)
        }
      } else {
        availableRelease = nil
        pending = nil
        cleanupStagedUpdate()
        statusMessage = "You’re up to date (Brok \(Self.shortVersion))."
        if interactive {
          presentUpToDateAlert()
        }
      }
    } catch is CancellationError {
      return
    } catch {
      errorMessage = error.localizedDescription
      if interactive {
        presentCheckErrorAlert(error.localizedDescription)
      }
    }
  }

  private func downloadAndInstall(_ release: BrokGitHubRelease, installImmediately: Bool) {
    guard !downloading else { return }
    guard let downloadURL = release.downloadURL else {
      errorMessage = "Brok \(release.version.description) has no macOS ZIP asset attached. Opening GitHub Releases…"
      NSWorkspace.shared.open(release.releasePageURL)
      return
    }

    cleanupStagedUpdate()
    downloading = true
    downloadProgress = 0
    errorMessage = nil
    stageText = "Downloading Brok \(release.version.description)…"

    let versionLabel = release.version.description
    downloadTask = Task { @MainActor [weak self] in
      guard let self else { return }
      let stageRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("brok-update-\(UUID().uuidString)", isDirectory: true)
      var succeeded = false
      defer {
        self.downloading = false
        self.downloadProgress = nil
        self.downloadTask = nil
        if !succeeded {
          try? FileManager.default.removeItem(at: stageRoot)
          self.stageText = nil
        }
      }

      do {
        try FileManager.default.createDirectory(at: stageRoot, withIntermediateDirectories: true)
        let zipURL = stageRoot.appendingPathComponent(release.assetName ?? "Brok-Bot-update.zip")
        let extractDir = stageRoot.appendingPathComponent("extracted", isDirectory: true)
        try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)

        // 1. Download archive from GitHub Releases
        let downloader = GitHubReleaseDownloader(destinationURL: zipURL) { fraction in
          Task { @MainActor [weak self] in
            guard let self, self.downloading else { return }
            self.downloadProgress = fraction
            if let fraction {
              let pct = Int((fraction * 100).rounded())
              self.stageText = "Downloading Brok \(versionLabel)… \(pct)%"
            }
          }
        }
        try await downloader.download(from: downloadURL)
        try Task.checkCancellation()

        // 2. Verify SHA-256 checksum (from GitHub asset digest, release notes, or SHA256SUMS.txt)
        self.downloadProgress = nil
        self.stageText = "Verifying SHA-256 checksum…"
        let expectedSHA256 = try await self.resolveExpectedSHA256(for: release)
        if let expectedSHA256 {
          let actualSHA256 = try await Task.detached(priority: .userInitiated) {
            try Self.sha256Hex(of: zipURL)
          }.value
          guard actualSHA256 == expectedSHA256 else {
            throw BrokError.invalid("Checksum verification failed for Brok \(versionLabel). The download was discarded.")
          }
        }
        try Task.checkCancellation()

        // 3. Extract with ditto (preserving framework symlinks) and validate bundle
        self.stageText = "Extracting Brok \(versionLabel)…"
        let stagedApp = try await Task.detached(priority: .userInitiated) {
          try Self.extractAndValidateApp(zipURL: zipURL, into: extractDir)
        }.value
        try? FileManager.default.removeItem(at: zipURL)
        try Task.checkCancellation()

        // 4. Mark ready for restart/install
        succeeded = true
        self.stagingRootURL = stageRoot
        self.stagedAppURL = stagedApp
        self.downloaded = true
        self.stageText = nil
        self.statusMessage = "Brok \(versionLabel) is ready to install."
        self.installNow = { [weak self] in
          self?.performStagedInstall()
        }

        if installImmediately {
          self.update()
        }
      } catch is CancellationError {
        self.statusMessage = "Update download cancelled."
      } catch {
        self.errorMessage = error.localizedDescription
        if installImmediately {
          self.presentInstallErrorAlert(error.localizedDescription, releasePage: release.releasePageURL)
        }
      }
    }
  }

  private func resolveExpectedSHA256(for release: BrokGitHubRelease) async throws -> String? {
    if let direct = release.expectedSHA256 { return direct }
    guard let sumsURL = release.checksumsURL, let assetName = release.assetName else { return nil }
    var request = URLRequest(url: sumsURL, timeoutInterval: 20)
    request.setValue("BrokBot/\(Self.shortVersion)", forHTTPHeaderField: "User-Agent")
    guard let (data, response) = try? await Self.checksumsSession.data(for: request),
      let http = response as? HTTPURLResponse,
      (200..<300).contains(http.statusCode),
      data.count <= 256 * 1024
    else { return nil }
    let text = String(decoding: data, as: UTF8.self)
    return BrokUpdateFeedParser.parseSHA256Sums(text, assetName: assetName)
  }

  private nonisolated static func sha256Hex(of fileURL: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: fileURL)
    defer { try? handle.close() }
    var hasher = SHA256()
    while true {
      let chunk = try handle.read(upToCount: 1_048_576) ?? Data()
      if chunk.isEmpty { break }
      hasher.update(data: chunk)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }

  private nonisolated static func extractAndValidateApp(zipURL: URL, into extractDir: URL) throws -> URL {
    let ditto = Process()
    ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    ditto.arguments = ["-x", "-k", zipURL.path, extractDir.path]
    let errPipe = Pipe()
    ditto.standardError = errPipe
    ditto.standardOutput = FileHandle.nullDevice
    try ditto.run()
    ditto.waitUntilExit()
    guard ditto.terminationStatus == 0 else {
      let msg = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      throw BrokError.invalid("Could not extract the update archive\(msg.isEmpty ? "." : ": \(msg)")")
    }

    let fm = FileManager.default
    let directApp = extractDir.appendingPathComponent("Brok.app", isDirectory: true)
    let stagedApp: URL
    if fm.fileExists(atPath: directApp.path) {
      stagedApp = directApp
    } else if let found = (try? fm.contentsOfDirectory(at: extractDir, includingPropertiesForKeys: nil))?
      .first(where: { $0.pathExtension.lowercased() == "app" })
    {
      stagedApp = found
    } else {
      throw BrokError.invalid("The downloaded release archive did not contain Brok.app.")
    }

    let plistURL = stagedApp.appendingPathComponent("Contents/Info.plist")
    guard let plistData = try? Data(contentsOf: plistURL),
      let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
      let bundleID = plist["CFBundleIdentifier"] as? String,
      bundleID == "com.brokbot.mac",
      let execName = plist["CFBundleExecutable"] as? String,
      !execName.isEmpty
    else {
      throw BrokError.invalid("The downloaded bundle is not a valid Brok Bot app.")
    }
    let execURL = stagedApp.appendingPathComponent("Contents/MacOS/\(execName)")
    guard fm.isExecutableFile(atPath: execURL.path) else {
      throw BrokError.invalid("The downloaded Brok.app executable is missing.")
    }

    // Clear quarantine flag on the extracted update so relaunch succeeds smoothly.
    let xattr = Process()
    xattr.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
    xattr.arguments = ["-dr", "com.apple.quarantine", stagedApp.path]
    xattr.standardOutput = FileHandle.nullDevice
    xattr.standardError = FileHandle.nullDevice
    try? xattr.run()
    xattr.waitUntilExit()

    return stagedApp
  }

  private func performStagedInstall() {
    guard let stagedApp = stagedAppURL, let stageRoot = stagingRootURL else {
      installing = false
      return
    }

    let targetApp: URL
    let currentBundle = Bundle.main.bundleURL
    if currentBundle.pathExtension.lowercased() == "app" {
      targetApp = currentBundle
    } else {
      let alert = NSAlert()
      alert.messageText = "Install Brok \(pending ?? "") to /Applications?"
      alert.informativeText =
        "Brok is running from a build folder instead of a packaged app bundle. Install the verified update into /Applications/Brok.app or reveal it in Finder?"
      alert.addButton(withTitle: "Install to /Applications")
      alert.addButton(withTitle: "Reveal in Finder")
      alert.addButton(withTitle: "Cancel")
      switch alert.runModal() {
      case .alertFirstButtonReturn:
        targetApp = URL(fileURLWithPath: "/Applications/Brok.app", isDirectory: true)
      case .alertSecondButtonReturn:
        installing = false
        NSWorkspace.shared.activateFileViewerSelecting([stagedApp])
        return
      default:
        installing = false
        return
      }
    }

    let pid = ProcessInfo.processInfo.processIdentifier
    let targetParent = targetApp.deletingLastPathComponent()
    let backupApp = targetParent.appendingPathComponent(".\(targetApp.lastPathComponent).brok-backup-\(pid)")
    let scriptURL = stageRoot.appendingPathComponent("install-update.sh")
    let script = """
    #!/bin/sh
    set -eu
    exec </dev/null >/dev/null 2>&1
    PID="$1"
    STAGED="$2"
    TARGET="$3"
    BACKUP="$4"
    STAGE_ROOT="$5"

    i=0
    while kill -0 "$PID" 2>/dev/null; do
      i=$((i + 1))
      if [ "$i" -ge 150 ]; then
        exit 1
      fi
      sleep 0.2
    done

    /usr/bin/xattr -dr com.apple.quarantine "$STAGED" 2>/dev/null || true
    rm -rf "$BACKUP"
    if [ -d "$TARGET" ]; then
      mv "$TARGET" "$BACKUP"
    fi

    if mv "$STAGED" "$TARGET" 2>/dev/null || /usr/bin/ditto "$STAGED" "$TARGET"; then
      /usr/bin/xattr -dr com.apple.quarantine "$TARGET" 2>/dev/null || true
      rm -rf "$BACKUP" "$STAGE_ROOT"
      /usr/bin/open -n "$TARGET"
    else
      if [ -d "$BACKUP" ] && [ ! -e "$TARGET" ]; then
        mv "$BACKUP" "$TARGET" 2>/dev/null || true
      fi
      exit 1
    fi
    """

    do {
      try script.write(to: scriptURL, atomically: true, encoding: .utf8)
      try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

      let fm = FileManager.default
      let writable = fm.isWritableFile(atPath: targetParent.path)
        && (!fm.fileExists(atPath: targetApp.path) || fm.isWritableFile(atPath: targetApp.path))

      if writable {
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = [scriptURL.path, "\(pid)", stagedApp.path, targetApp.path, backupApp.path, stageRoot.path]
        helper.standardInput = FileHandle.nullDevice
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        try helper.run()
      } else {
        // Elevate cleanly with AppleScript's `quoted form of` so paths with spaces are safe,
        // closing all stdio FDs so `do shell script` returns immediately before app termination.
        let appleScript = """
        on run argv
          set cmd to "/bin/sh " & quoted form of (item 1 of argv) & " " & quoted form of (item 2 of argv) & " " & quoted form of (item 3 of argv) & " " & quoted form of (item 4 of argv) & " " & quoted form of (item 5 of argv) & " " & quoted form of (item 6 of argv) & " </dev/null >/dev/null 2>&1 &"
          do shell script cmd with administrator privileges
        end run
        """
        let osa = Process()
        osa.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        osa.arguments = ["-e", appleScript, scriptURL.path, "\(pid)", stagedApp.path, targetApp.path, backupApp.path, stageRoot.path]
        osa.standardInput = FileHandle.nullDevice
        osa.standardOutput = FileHandle.nullDevice
        osa.standardError = FileHandle.nullDevice
        try osa.run()
        osa.waitUntilExit()
        guard osa.terminationStatus == 0 else {
          installing = false
          errorMessage = "Administrator permission was cancelled. You can try again or reveal the downloaded Brok.app in Finder."
          return
        }
      }

      stageText = "Installing & relaunching…"
      NSApp.terminate(nil)
    } catch {
      installing = false
      errorMessage = "Could not start the update installer: \(error.localizedDescription)"
    }
  }

  private func cleanupStagedUpdate() {
    if let root = stagingRootURL {
      try? FileManager.default.removeItem(at: root)
    }
    stagingRootURL = nil
    stagedAppURL = nil
    forgetDownload()
  }

  private func confirmIfTasksRunning() -> Bool {
    let running = activeTasks()
    guard running > 0 else { return true }
    let alert = NSAlert()
    alert.messageText = running == 1 ? "1 task is still running" : "\(running) tasks are still running"
    alert.informativeText =
      "The update restarts Brok and stops \(running == 1 ? "it" : "them"). Wait for tasks to finish or restart now?"
    alert.addButton(withTitle: "Restart and update")
    alert.addButton(withTitle: "Later")
    return alert.runModal() == .alertFirstButtonReturn
  }

  private func presentUpdateAvailableAlert(_ release: BrokGitHubRelease) {
    let alert = NSAlert()
    alert.messageText = "Brok \(release.version.description) is available"
    let summary = release.releaseNotes
      .components(separatedBy: .newlines)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty && !$0.hasPrefix("```") }
      .prefix(6)
      .joined(separator: "\n")
    let base = "You currently have Brok \(Self.shortVersion). Brok can download, verify, and install the latest GitHub release automatically."
    alert.informativeText = summary.isEmpty ? base : "\(base)\n\n\(String(summary.prefix(500)))"
    alert.addButton(withTitle: downloaded ? "Restart and update" : "Download & Install")
    alert.addButton(withTitle: "View on GitHub")
    alert.addButton(withTitle: "Later")
    switch alert.runModal() {
    case .alertFirstButtonReturn:
      update()
    case .alertSecondButtonReturn:
      NSWorkspace.shared.open(release.releasePageURL)
    default:
      break
    }
  }

  private func presentUpToDateAlert() {
    let alert = NSAlert()
    alert.messageText = "You’re up to date!"
    alert.informativeText = "Brok \(Self.version) is currently the newest version available on GitHub Releases."
    alert.addButton(withTitle: "OK")
    alert.runModal()
  }

  private func presentCheckErrorAlert(_ message: String) {
    let alert = NSAlert()
    alert.messageText = "Could not check for updates"
    alert.informativeText = message
    alert.addButton(withTitle: "OK")
    alert.addButton(withTitle: "Open GitHub Releases")
    if alert.runModal() == .alertSecondButtonReturn {
      NSWorkspace.shared.open(BrokUpdateFeedParser.githubReleasesPageURL)
    }
  }

  private func presentInstallErrorAlert(_ message: String, releasePage: URL) {
    let alert = NSAlert()
    alert.messageText = "Update failed"
    alert.informativeText = message
    alert.addButton(withTitle: "OK")
    alert.addButton(withTitle: "Open GitHub Release")
    if alert.runModal() == .alertSecondButtonReturn {
      NSWorkspace.shared.open(releasePage)
    }
  }

  // MARK: - Sparkle delegate (used when SUFeedURL + SUPublicEDKey are configured)

  func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
    pending = item.displayVersionString
  }

  func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
    pending = nil
    forgetDownload()
  }

  /// The install handler belongs to one update cycle. When that cycle ends without an install,
  /// the handler is dead, and the button must open Sparkle's window again.
  private func forgetDownload() {
    installNow = nil
    downloaded = false
    installing = false
  }

  func updater(_ updater: SPUUpdater, didAbortWithError error: Error) { forgetDownload() }

  /// "Skip This Version" in Sparkle's window: the button goes too.
  func updater(
    _ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice,
    forUpdate updateItem: SUAppcastItem, state: SPUUserUpdateState
  ) {
    guard choice == .skip else { return }
    pending = nil
    forgetDownload()
  }

  /// Only when the user turned on automatic installs. Returning true keeps the download for the
  /// Update button; Sparkle still installs it when Brok quits.
  func updater(
    _ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
    immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
  ) -> Bool {
    pending = item.displayVersionString
    installNow = immediateInstallHandler
    downloaded = true
    return true
  }

  var checksAutomatically: Bool {
    get {
      if let controller { return controller.updater.automaticallyChecksForUpdates }
      return UserDefaults.standard.object(forKey: Self.autoCheckKey) as? Bool ?? true
    }
    set {
      if let controller {
        controller.updater.automaticallyChecksForUpdates = newValue
        if !newValue { controller.updater.automaticallyDownloadsUpdates = false }
      } else {
        UserDefaults.standard.set(newValue, forKey: Self.autoCheckKey)
        if !newValue { UserDefaults.standard.set(false, forKey: Self.autoInstallKey) }
        scheduleAutoCheck()
      }
      objectWillChange.send()
    }
  }
  var installsAutomatically: Bool {
    get {
      if let controller { return controller.updater.automaticallyDownloadsUpdates }
      return UserDefaults.standard.bool(forKey: Self.autoInstallKey)
    }
    set {
      if let controller {
        controller.updater.automaticallyDownloadsUpdates = newValue
      } else {
        UserDefaults.standard.set(newValue, forKey: Self.autoInstallKey)
        if newValue, let release = availableRelease, !downloaded, !downloading, release.downloadURL != nil {
          downloadAndInstall(release, installImmediately: false)
        }
      }
      objectWillChange.send()
    }
  }
}

/// Shown only while a new version is waiting: beside Settings in the tab band, and as a
/// full-width row in the sidebar, where the footer has no room for it.
struct UpdateButton: View {
  var wide = false
  @ObservedObject private var updates = Updates.shared
  var body: some View {
    if let version = updates.pending {
      Button { updates.update() } label: {
        HStack(spacing: 5) {
          if updates.downloading {
            ProgressView().controlSize(.mini)
          } else {
            InterfaceIcon(systemName: "arrow.down.circle", size: 13)
          }
          if wide {
            Text(wideLabel(version))
            Spacer(minLength: 0)
          } else {
            Text(updates.downloading ? "Updating…" : "Update")
          }
        }
      }.buttonStyle(PrimaryButton()).fixedSize(horizontal: !wide, vertical: true)
        .disabled(updates.downloading)
        .help(updates.downloaded ? "Install Brok \(version) and relaunch" : "Download and install Brok \(version)")
        .accessibilityLabel(wideLabel(version))
    }
  }

  private func wideLabel(_ version: String) -> String {
    if updates.downloading { return updates.stageText ?? "Downloading Brok \(version)…" }
    return updates.downloaded ? "Restart to update to \(version)" : "Update to Brok \(version)"
  }
}

struct UpdatesSettings: View {
  @ObservedObject private var updates = Updates.shared
  @Environment(\.palette) private var p

  private static let sparkleInfo =
    "Brok reads its configured update feed, once a day when the automatic check is on. The request includes this app’s version and nothing else about you. Install replaces this app and reopens it. Your settings and library stay. An update is installed only when its signature matches Brok's update key."
  private static let githubInfo =
    "Brok checks GitHub Releases (github.com/sam-eer12/brok-bot) once a day when automatic checks are on. Downloads come only from GitHub over HTTPS, are checked against SHA-256 checksums, replace Brok.app in place, and reopen it while keeping your settings and library."

  var body: some View {
    SettingsGroup("Updates", info: updates.usesSparkle ? Self.sparkleInfo : Self.githubInfo) {
      HStack(spacing: 8) {
        Text("Brok \(Updates.version)")
        Spacer()
        if updates.checking {
          ProgressView().controlSize(.small)
        }
        Button(updates.checking ? "Checking…" : "Check now") {
          updates.check(interactive: false)
        }
        .disabled(updates.checking || updates.downloading)
      }

      if updates.downloading {
        VStack(alignment: .leading, spacing: 6) {
          HStack(spacing: 8) {
            Text(updates.stageText ?? "Downloading update…")
              .font(UIStyle.meta)
              .foregroundStyle(p.ink)
            Spacer()
            Button("Cancel") { updates.cancelDownload() }
              .buttonStyle(QuietButton())
          }
          if let progress = updates.downloadProgress {
            ProgressView(value: progress, total: 1.0)
              .progressViewStyle(.linear)
          } else {
            ProgressView()
              .progressViewStyle(.linear)
          }
        }
      } else if let version = updates.pending {
        HStack(spacing: 10) {
          InterfaceIcon(systemName: "arrow.down.circle", size: 14).foregroundStyle(p.accent)
          VStack(alignment: .leading, spacing: 2) {
            Text(updates.downloaded ? "Brok \(version) is ready to install" : "Brok \(version) is available")
              .role(.body)
            if let release = updates.availableRelease {
              Link("Release notes on GitHub", destination: release.releasePageURL)
                .font(UIStyle.meta)
            }
          }
          Spacer()
          Button(updates.downloaded ? "Restart to update" : "Download & Install") { updates.update() }
            .buttonStyle(PrimaryButton())
        }
      }

      if let error = updates.errorMessage {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text(error)
            .font(UIStyle.meta)
            .foregroundStyle(p.danger)
            .fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: 8)
          Link("Releases", destination: BrokUpdateFeedParser.githubReleasesPageURL)
            .font(UIStyle.meta)
        }
      } else if let status = updates.statusMessage, updates.pending == nil, !updates.downloading {
        SettingsNote(status)
      }

      Toggle(
        "Check for updates automatically",
        isOn: Binding(get: { updates.checksAutomatically }, set: { updates.checksAutomatically = $0 }))
      Toggle(
        updates.usesSparkle ? "Download and install updates automatically" : "Download updates automatically",
        isOn: Binding(get: { updates.installsAutomatically }, set: { updates.installsAutomatically = $0 })
      ).disabled(!updates.checksAutomatically)

      SettingsNote(
        updates.usesSparkle
          ? "With the automatic check on, Brok reads its configured update feed once a day and sends only this app’s version. An update installs only when its signature matches Brok's update key."
          : "Checks GitHub Releases (sam-eer12/brok-bot) daily. Updates are downloaded over HTTPS from GitHub, verified with SHA-256, and installed in place."
      )
    }
  }
}
