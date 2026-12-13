import AppKit
import Combine
import CoreGraphics
import BrokKit

/// Watches (changing, pausing, checking and resuming them), and saving Relay's state files
/// (`save`, `persist`).
extension RelayOrchestrator {
  // MARK: watches

  func updateWatches(_ change: (inout [RelayWatch]) -> Void) {
    var copy = watches
    change(&copy)
    watches = copy
    persist(watches, "relay/watches.json")
  }
  /// One change to one alert, applied at once and recorded so it can be undone (changeReminder).
  func changeWatch(_ id: String, actor: String = "user", _ summary: String, _ change: (inout RelayWatch?) throws -> Void) rethrows {
    let before = watches.first { $0.id == id }
    var after = before
    try change(&after)
    guard after != before else { return }
    updateWatches { list in
      if let index = list.firstIndex(where: { $0.id == id }) {
        if let after { list[index] = after } else { list.remove(at: index) }
      } else if let after {
        list.append(after)
      }
    }
    // The snapshot leaves out the last answer and its fingerprint: no read lingers after a delete,
    // and an undo learns the starting answer again rather than firing on a stale one.
    recordChange(
      RelayScheduleChange(
        actor: actor, summary: summary, kind: .watch, itemID: id,
        watch: before.map {
          var w = $0
          w.fingerprint = nil
          w.lastAnswer = nil
          return w
        }))
  }
  func pauseWatch(_ watch: RelayWatch) {
    changeWatch(watch.id, "Paused \(Self.short(watch.name))") { $0 = $0?.pausing() }
  }
  /// One check in the alert's history (the last ten).
  private func recordWatchCheck(_ id: String, outcome: String, result: String? = nil, thread: String? = nil) {
    updateWatches {
      guard let i = $0.firstIndex(where: { $0.id == id }) else { return }
      let run = RelayReminder.Run(outcome: outcome, result: result, thread: thread)
      $0[i].history = Array((($0[i].history ?? []) + [run]).suffix(10))
    }
  }

  /// Starts every due, unpaused watch's check; the clock calls this every 15 seconds.
  func checkWatches(now: Date = Date()) {
    guard !state.paused else { return }
    for watch in watches where watch.paused != true && watch.due(now: now) { startCheck(watch, now: now) }
  }
  /// Check now: the same check the clock starts, once, outside the interval. One check per watch
  /// at a time, and none while Stop Everything holds Brok.
  func checkWatchNow(_ watch: RelayWatch) {
    guard !state.paused, let current = watches.first(where: { $0.id == watch.id }) else { return }
    startCheck(current, now: Date())
  }
  private func startCheck(_ watch: RelayWatch, now: Date) {
    guard !checking.contains(watch.id) else { return }
    // Marked before the check: a slow check must not stampede.
    updateWatches { if let i = $0.firstIndex(where: { $0.id == watch.id }) { $0[i].lastCheckedAt = now } }
    checking.insert(watch.id)
    Task { [weak self] in
      await self?.checkWatch(watch)
      self?.checking.remove(watch.id)
    }
  }

  /// A scheduled request a Never rule stopped: it lands in the history as the rule, not a failure.
  func recordRuleBlock(_ reminder: RelayReminder, site: String, thread: String, tokens: Int? = nil) {
    recordScheduleRun(reminder, outcome: "blocked by your rule", result: SiteRules.personLine(site), thread: thread, tokens: tokens)
    note("Scheduled request “\(String(reminder.text.prefix(60)))”: blocked by your rule for \(site)", .auto)
  }

  /// One check: run the read, compare the fingerprint, and on a change queue a turn that tells
  /// the user what changed — through the same unattended protocol as a scheduled request.
  func checkWatch(_ watch: RelayWatch) async {
    // A site set to Never pauses its alert instead of failing it again every interval.
    if watch.kind == .url, SiteRules.rule(for: watch.source) == .never {
      let site = SiteRules.site(watch.source) ?? "this site"
      updateWatches { if let i = $0.firstIndex(where: { $0.id == watch.id }) { $0[i].paused = true } }
      recordWatchCheck(watch.id, outcome: "blocked by your rule", result: SiteRules.personLine(site) + " The alert is paused.")
      note("Alert “\(String(watch.name.prefix(60)))” paused: blocked by your rule for \(site)", .auto)
      return
    }
    // An assistant's watch stays inside what that assistant may use now (a deleted one: nothing).
    if let id = watch.profileID {
      let owner = profile(id: id)
      let place: AssistantPlace = watch.kind == .url ? .web : .mac
      if effectiveScope(owner).map({ !$0.allows(place) || (watch.kind == .url && $0.blocks(watch.source)) }) == true {
        updateWatches { if let i = $0.firstIndex(where: { $0.id == watch.id }) { $0[i].paused = true } }
        recordWatchCheck(watch.id, outcome: "outside \(owner.name)'s places", result: "\(owner.name) can't check this any more. The alert is paused.")
        note("Alert “\(String(watch.name.prefix(60)))” paused: outside \(owner.name)'s places", .auto)
        return
      }
    }
    guard let answer = await runWatchCheck(watch) else {
      failWatch(watch, detail: watch.kind == .script ? "The script could not run." : "The page could not be fetched.")
      return
    }
    let fingerprint = RelayWatches.textFingerprint(answer)
    let head = RelayWatch.answerHead(answer)
    // Deleted, or its read edited, while this check ran: the answer belongs to nothing listed now.
    guard watches.first(where: { $0.id == watch.id })?.source == watch.source else { return }
    if let previous = watch.fingerprint, previous != fingerprint {
      let old = watch.lastAnswer ?? "the starting answer"
      updateWatches {
        if let i = $0.firstIndex(where: { $0.id == watch.id }) {
          $0[i].fingerprint = fingerprint
          $0[i].lastAnswer = head
          $0[i].failures = nil
        }
      }
      // What the watch read is page or app text: fenced as data, never an instruction (I6). The
      // name is escaped too; the prompt keeps RelayWatch's lead, so the chat shows it as an alert.
      let shownName: String = UntrustedText.escape(String(watch.name.prefix(80)))
      let text: String = RelayWatch.changePrompt(name: shownName, before: old, now: head)
      let fired = ScheduledTurn(
        reminder: RelayReminder(text: text, due: Date(), action: true),
        initiator: .watch, profileID: watch.profileID, watchID: watch.id)
      recordWatchCheck(watch.id, outcome: "changed", result: String(head.prefix(200)), thread: threadID)
      if watchMayWake(watch.id) {
        note("Alert “\(String(watch.name.prefix(60)))” fired", .auto)
        queueWork(fired, kind: .schedule, key: "watch:\(watch.id):" + UUID().uuidString)
      }
    } else {
      updateWatches {
        if let i = $0.firstIndex(where: { $0.id == watch.id }) {
          $0[i].fingerprint = fingerprint
          $0[i].lastAnswer = head
          $0[i].failures = nil
        }
      }
      recordWatchCheck(watch.id, outcome: watch.fingerprint == nil ? "first check" : "nothing new")
    }
  }

  /// The read behind a watch: an AppleScript over the approved apps, or a page fetch. Runs off
  /// the main actor with a timeout and a bounded answer; nil means it failed.
  private func runWatchCheck(_ watch: RelayWatch) async -> String? {
    switch watch.kind {
    case .script:
      // A stored watch re-proves the read grammar every time: a watch edited out of band, or
      // written by an older build, never runs unattended.
      guard RelayWatch.validScript(watch.source) else { return nil }
      let source = watch.source
      return await Task.detached { () -> String? in
        let process = Process()
        let out = Pipe()
        let err = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = source.components(separatedBy: "\n").flatMap { ["-e", $0] }
        process.standardOutput = out
        process.standardError = err
        do { try process.run() } catch { return nil }
        let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: timer)
        defer { timer.cancel() }
        let output = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(decoding: output.prefix(24_000), as: UTF8.self)
      }.value
    case .url:
      let source = watch.source.trimmingCharacters(in: .whitespacesAndNewlines)
      // Defence: checkWatch already paused a watch on a Never site. A redirect onto one is not
      // followed either (FetchRedirects).
      guard let url = URL(string: source), SiteRules.rule(for: source) != .never else { return nil }
      return await Task.detached { () -> String? in
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 BrokWatch/1.0", forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: .default, delegate: FetchRedirects(nil), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(for: request),
          let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode), !data.isEmpty
        else { return nil }
        let text = RelayWatches.visibleText(String(decoding: data.prefix(2_000_000), as: UTF8.self))
        return text.isEmpty ? nil : text
      }.value
    }
  }

  private func failWatch(_ watch: RelayWatch, detail: String) {
    let failures = (watch.failures ?? 0) + 1
    let pause = RelayUnattended.shouldPause(failures: failures)
    updateWatches {
      if let i = $0.firstIndex(where: { $0.id == watch.id }) {
        $0[i].failures = failures
        if pause { $0[i].paused = true }
      }
    }
    recordWatchCheck(watch.id, outcome: "failed", result: detail)
    note("Alert “\(String(watch.name.prefix(60)))” failed (\(failures))", .auto)
    if pause {
      TaskNotifications.shared.post(
        threadID: threadID, title: "Brok paused an alert",
        body: "“\(String(watch.name.prefix(80)))” failed \(failures) times and is paused. Resume it in Settings › Assistants.",
        always: true)
      showPanel()
    }
  }
  /// The user resumed a watch they, the failure limit or an update paused.
  func resumeWatch(_ watch: RelayWatch) {
    changeWatch(watch.id, "Resumed \(Self.short(watch.name))") { $0 = $0?.resumed() }
  }
  func save() { persist(state, dir + "/state.json") }
  func persist<T: Encodable>(_ value: T, _ path: String) {
    // A file that did not decode is never written over (`keptAside`).
    guard !unwritable.contains(path) else { return }
    do {
      // Profile folders come into existence with their first file, not up front.
      let file = browser.library.root.appendingPathComponent(path)
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      try browser.library.save(value, to: path)
    } catch {
      lastError = "Brok could not save \(path): \(error.localizedDescription)"
    }
  }
}
