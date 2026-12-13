import AppKit
import Combine
import CoreServices
import Foundation
import BrokKit

/// Detached jobs (`computer_run` with `detach`), step pictures, and the secret and own-step checks on tool answers.
extension ComputerHost {
  // MARK: detached jobs

  /// `computer_run` with `detach`: the command runs on inside the computer after this turn, in its
  /// own session with its output in a capped file there (the helper's `job_start`), and `watchJobs`
  /// reports its end in this task's chat. Only in a computer of Brok's own; at most
  /// `ComputerJobs.limit` at once.
  func startJob(_ command: String, task id: String, computer: Computer, browser: BrowserModel) async throws
    -> [String: Any]
  {
    if let refusal = ComputerJobs.placeRefusal(computer.place, machine: placeName(computer)) { throw BrokError.invalid(refusal) }
    guard command.count <= 8_000 else { throw BrokError.invalid("command is at most 8000 characters.") }
    let paid = computer.place.capabilities.paid
    // A job keeps a paid computer billing: a run nobody started by hand starts none, unless the
    // person let that assistant's schedules use the computer.
    if paid, browser.isUnattended(task: id), !computer.hosted.fromSchedules {
      throw BrokError.invalid(
        "\(computer.place.label) bills while a detached job runs, so a run nobody started by hand does not start one.")
    }
    guard computer.jobs.filter(\.running).count < ComputerJobs.limit else {
      throw BrokError.invalid(
        "Brok's computer already runs \(ComputerJobs.limit) detached jobs. Wait for one to end, or ask the user to stop one in its Computer tab.")
    }
    // Its message goes to the chat that started it, never to another (a Main chat may be marked).
    guard let thread = browser.threadID(forTask: id) else { throw BrokError.invalid(ComputerPolicy.notAssistant) }
    let job = ComputerJob(id: UUID().uuidString.lowercased(), name: ComputerJobs.name(command), thread: thread, startedAt: Date())
    _ = try await shellLink(computer).call("job_start", ["job": job.id, "command": command])
    computer.jobs.append(job)
    saveJobs(computer)
    watchJobs(computer)
    MacAwake.shared.refresh()
    // Fixed words only: nothing the helper wrote reaches the model unfenced.
    let reset = computer.mode == .throwaway ? " This computer is Throwaway, so the job also ends when it is reset after this task." : ""
    let cost = paid
      ? " This computer runs on \(computer.place.label) and costs money while it runs; it pauses when idle and the job waits." : ""
    let hours: Int = Int(ComputerJobs.timeLimit / 3600)
    let note: String = "It keeps running after this turn, up to \(hours) hours. Brok posts one message in this chat when it ends; no turn starts by itself. Read its output so far with computer_read_file." + reset + cost
    return [
      "started": job.name, "output_file": ComputerJobs.logPath(job.id),
      "note": note,
    ]
  }
  /// While a job runs and the computer is on, its state is read every ten seconds; the watch ends
  /// when no job runs or the computer stops, and a start (`startUp`) or a new job begins it again.
  func watchJobs(_ computer: Computer) {
    guard computer.jobWatch == nil, computer.jobs.contains(where: \.running) else { return }
    computer.jobWatch = Task { [weak self, weak computer] in
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: 10_000_000_000)
        guard let self, let computer, computer.state == .running, computer.jobs.contains(where: \.running) else { break }
        await self.pollJobs(computer)
      }
      computer?.jobWatch = nil
    }
  }
  /// One look at the running jobs, only while the helper answers nothing else (it answers one
  /// request at a time) and no reset runs. What comes back is the computer's word: ComputerJobs.ended
  /// reads only its typed fields.
  private func pollJobs(_ computer: Computer) async {
    let running = computer.jobs.filter(\.running)
    guard !running.isEmpty, computer.helper.isOpen, computer.helper.idle, !computer.resetting else { return }
    guard let answer = try? await shellLink(computer).call("job_status", ["ids": running.map(\.id)], timeout: 15),
      let entries = answer["jobs"] as? [String: Any]
    else { return }
    for job in running {
      let entry = entries[job.id] as? [String: Any]
      guard let found = ComputerJobs.ended(entry, startedAt: job.startedAt, now: Date()) else { continue }
      // Still running past its time by the clock: it is stopped before it is reported, so nothing
      // keeps running untracked.
      if entry?["running"] as? Bool == true {
        _ = try? await shellLink(computer).call("job_stop", ["job": job.id], timeout: 15)
      }
      endJob(job.id, found.end, tail: found.tail, in: computer)
    }
  }
  /// A job ended: it is kept with how it ended and the end of its output, and its message goes out.
  private func endJob(_ id: String, _ end: ComputerJob.End, tail: String?, in computer: Computer) {
    guard let index = computer.jobs.firstIndex(where: { $0.id == id && $0.running }) else { return }
    computer.jobs[index].end = end
    computer.jobs[index].tail = tail.map { String($0.suffix(8_000)) }
    saveJobs(computer)
    deliverJobMessages()
    MacAwake.shared.refresh()
  }
  /// Detached jobs running in computers on this Mac (Docker and the built-in one), which idle
  /// sleep would suspend mid-job: Keep the Mac awake counts them (`MacAwake.refresh`).
  var localJobsRunning: Int {
    computers.values.filter { [.docker, .builtIn].contains($0.place) }.reduce(0) { $0 + $1.jobs.filter(\.running).count }
  }
  /// Every running job of a computer ends with it: a reset, a restart or Delete.
  func endJobs(_ computer: Computer, _ end: ComputerJob.End) {
    for job in computer.jobs where job.running { endJob(job.id, end, tail: nil, in: computer) }
  }
  /// Stop job in the inspector's Computer tab: the person's own act, so no card. The job's whole
  /// process group inside is ended (TERM, then KILL), and it is reported as stopped.
  func stopJob(_ id: String, in computer: Computer) async {
    guard computer.jobs.contains(where: { $0.id == id && $0.running }) else { return }
    guard computer.state == .running, computer.helper.isOpen else {
      notice = "Start \(assistantName(computer.id))'s computer first, so Brok can stop the job inside it."
      return
    }
    do {
      _ = try await shellLink(computer).call("job_stop", ["job": id], timeout: 15)
      endJob(id, .stopped, tail: nil, in: computer)
    } catch {
      notice = "The job could not be stopped: " + AgentPrivacy.redact(error.localizedDescription)
    }
  }
  /// Each ended job's one message, into its chat once that chat is not working (a turn in flight
  /// would write over it); never a turn of its own. `sweep` calls this again when runs change. A
  /// chat that is gone takes no message: the job is only noted in Activity.
  func deliverJobMessages() {
    guard let relay = RelayOrchestrator.shared else { return }
    for computer in computers.values {
      var changed = false
      for (index, job) in computer.jobs.enumerated() where !job.running && !job.reported {
        let text = ComputerJobs.message(job, computer: "\(assistantName(computer.id))'s computer")
        switch relay.agent.postNotice(text, into: job.thread) {
        case true?: break
        case false?: continue
        case nil: relay.note("A detached job in \(assistantName(computer.id))'s computer ended; its chat is gone", .auto)
        }
        computer.jobs[index].reported = true
        changed = true
      }
      if changed { saveJobs(computer) }
    }
  }
  /// The jobs a computer keeps (ComputerJobs.trimmed), in memory and in the saved record.
  private func saveJobs(_ computer: Computer) {
    computer.jobs = ComputerJobs.trimmed(computer.jobs)
    let jobs = computer.jobs
    updateSaved { saved in
      var all = saved.jobs ?? [:]
      all[computer.id] = jobs.isEmpty ? nil : jobs
      saved.jobs = all
    }
  }

  /// A step's picture once the step returned (StepPictures, masked: stepPicture), dropped while the
  /// helper answers anything else or the last picture is on its way; the next step may wait behind
  /// it, so only computers on this Mac (call's docker and builtIn) take it.
  func picture(after computer: Computer, step: String, task: String) {
    guard !computer.picturing, computer.helper.idle else { return }
    computer.picturing = true
    Task {
      let png = await stepPicture(computer)
      computer.picturing = false
      if let png { StepPictures.shared.keep(png, step: step, task: task) }
    }
  }

  /// On the person's own machine, nothing is looked at while a password manager is in front or
  /// among the apps a tree walked: the helper names the front app with every screenshot and tree
  /// (and every app the tree walked), and the Mac's own list decides (RelayAutonomy.holdsSecrets).
  /// A front app the helper could not tell fails closed. The answer, picture and all, is dropped.
  func refuseSecrets(_ answer: [String: Any], computer: Computer) throws {
    guard computer.place == .ownMachine else { return }
    guard answer["front_known"] as? Bool == true else {
      throw BrokError.invalid(
        "Brok could not tell which app is in front on \(placeName(computer)), so it did not look. On a Mac, allow Automation for System Events for the SSH session.")
    }
    func secret(_ entry: [String: Any]) -> Bool {
      let app = String((entry["app"] as? String ?? "").prefix(200))
      let bundle = String((entry["bundle"] as? String ?? "").prefix(200))
      return RelayAutonomy.holdsSecrets(app: app, bundleID: bundle.isEmpty ? nil : bundle)
    }
    let walked = (answer["apps"] as? [[String: Any]] ?? []).prefix(50)
    if secret(answer) {
      throw BrokError.invalid("A password manager is in front on \(placeName(computer)); Brok did not look.")
    }
    if walked.contains(where: secret) {
      throw BrokError.invalid("A password manager has a window the tree would read on \(placeName(computer)); Brok did not look.")
    }
    // More apps than the helper lists: one it did not name could hold secrets.
    if OwnMachinePolicy.appsCut(answer) {
      throw BrokError.invalid(
        "The tree on \(placeName(computer)) would read windows of more than 50 apps; Brok did not look. Name a window to read.")
    }
  }
  /// The size of a screen picture, at most 8 MB, read from its PNG signature and IHDR by hand, so
  /// nothing else the computer sends ever reaches ImageIO (ScreenPicture, pure): exactly 1280×800
  /// from Brok's own computers through the helper, at most 1280 a side from the person's own
  /// machine (its helper scales to fit) and from Cua Driver. Off the main actor: it reads only
  /// its arguments and ComputerPolicy's constants.
  nonisolated static func screenSize(_ png: Data, rule: ScreenPicture.Rule) -> (width: Int, height: Int)? {
    ScreenPicture.size(png, rule: rule)
  }
  /// A PNG under the helper's transport limit, as a JPEG when it has to be (BrowserModel's rule).
  static func transportPicture(_ png: Data) -> (data: Data, kind: String) {
    var picture = png
    var kind = "image/png"
    if picture.count >= 1_200_000, let bitmap = NSBitmapImageRep(data: png) {
      for quality in [0.85, 0.6, 0.35] where picture.count >= 1_200_000 {
        guard let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: quality]) else { break }
        (picture, kind) = (jpeg, "image/jpeg")
      }
    }
    return (picture, kind)
  }

  /// One act on the person's own machine as it is (ApprovalDoor.answer, `.ownMachine`): it asks on a card
  /// that says exactly what it does there (OwnCard.step, from the normalized arguments `a`), and
  /// runs without one only in a task at Proactive. Watching needs no card; the Outbox and
  /// clipboard tools decide on their own. A step that takes the person's password goes, at every
  /// level, to a person card they do themselves (the answer it returns); the model never types it.
  func allowOwnStep(
    _ name: String, _ a: [String: Any], task id: String, computer: Computer, browser: BrowserModel
  ) async throws -> [String: Any]? {
    guard !OwnMachinePolicy.watchTools.contains(name), !OwnMachinePolicy.ownCardTools.contains(name) else { return nil }
    let relay = browser.relayTask(id, browser.tasks[id])
    let text = (a["text"] ?? a["command"]) as? String
    let answer = ApprovalDoor.answer(
      .init(
        .ownMachine(tool: name, key: a["key"] as? String, text: text),
        browser.standing(task: id, else: RelayOrchestrator.standing(relay, present: true)), taskID: id),
      facts: .init(
        secureField: false, botCheck: false, pays: .no, covered: false, path: nil, hostKeyChanged: nil,
        runsAnything: false, ref: "")
    )
    if answer == .blocked(.secret), let shared = RelayOrchestrator.shared {
      return browser.raiseStep(.root(machine: placeName(computer), command: text ?? ""), task: id, relay: shared)
    }
    if try answer.decision() == .auto { return nil }
    guard let askRelay = relay ?? RelayOrchestrator.shared else { throw BrokError.invalid(ActionAdmission.needsPerson) }
    guard let card = OwnCard.step(tool: name, machine: placeName(computer), arguments: a) else {
      throw BrokError.invalid(OwnCard.unshowable)
    }
    let human = await askRelay.confirmAnswer(
      card.title, card.detail, button: "Allow once", thread: browser.threadID(forTask: id), more: card.more,
      moreName: name == "computer_run" ? "the command" : "the text", moreOpen: card.more != nil,
      picture: name == "computer_click" || name == "computer_scroll" ? computer.screen : nil)
    guard human == .yes else { throw BrokError.invalid(human == .no ? OwnCard.declinedStep : ActionAdmission.needsPerson) }
    guard browser.tasks[id]?.finished == false else { throw BrokError.invalid("The task ended while awaiting approval") }
    // The person took over while the card waited: their hands, not the assistant's.
    guard computer.control == .assistant else { throw BrokError.invalid(ComputerPolicy.personHasControl) }
    return nil
  }
}
