import AppKit
import Combine
import CoreServices
import Foundation
import BrokKit

/// The person and the computer: watching, taking over, handing back, pausing and resuming.
extension ComputerHost {
  // MARK: watch, take over, hand back, pause

  /// The trail row of a task's `computer_*` step opens that assistant's computer, watch-first:
  /// the screen shows and the person holds nothing until Take control.
  func showWatching(task id: String) {
    guard let profile = browser?.taskAssistant(id)?.profile else { return }
    AssistantInspector.shared.show(profile.id, tab: .activity)
  }

  /// A panel or window that shows the screen: polling runs while one is on screen.
  func watch(_ computer: Computer, _ on: Bool) {
    computer.watchers = max(0, computer.watchers + (on ? 1 : -1))
    computer.viewClosedAt = computer.watchers > 0 ? nil : computer.viewClosedAt ?? Date()
    // The built-in computer's screen is the framework's own live view: nothing to poll.
    if computer.watchers > 0, computer.poller == nil, computer.place != .builtIn {
      computer.poller = Task { [weak self, weak computer] in
        while let computer, computer.watchers > 0, !Task.isCancelled {
          await self?.refreshScreen(computer)
          let fast = computer.control == .person
          // A hosted computer's pictures come over the person's connection: half as often.
          let pace: UInt64 = computer.place == .docker || computer.place == .macOS ? 1 : 2
          try? await Task.sleep(nanoseconds: (fast ? 350_000_000 : 900_000_000) * pace)
        }
        computer?.poller = nil
      }
    }
  }
  private func refreshScreen(_ computer: Computer) async {
    if let mac = computer.machine as? MacVirtualComputer {
      guard mac.isRunning, computer.control != .person,
        let png = try? mac.preview(), let image = NSImage(data: png) else { return }
      computer.screen = image
      computer.screenWidth = ComputerPolicy.screenWidth
      computer.screenHeight = ComputerPolicy.screenHeight
      return
    }
    guard computer.state == .running, computer.helper.isOpen, !computer.busy || computer.control == .person else { return }
    guard let shot = try? await screenCall(computer, "screenshot", timeout: 10, driver: false), let base64 = shot["png"] as? String,
      let png = Data(base64Encoded: base64), let size = Self.screenSize(png, rule: pictureRule(computer)),
      let image = NSImage(data: png)
    else { return }
    computer.screen = image
    computer.screenWidth = size.width
    computer.screenHeight = size.height
  }
  /// Take over: control passes now, or when the step in flight ends; the assistant's next
  /// computer tool refuses until Hand back.
  func takeOver(_ computer: Computer) {
    guard computer.control == .assistant else { return }
    if let mac = computer.machine as? MacVirtualComputer, !mac.isReady { mac.pauseAutomaticSetup() }
    let next = ComputerHold.next(computer.control, .takeOver(stepInFlight: computer.busy))
    if next == .person { grantControl(computer) } else { computer.control = next }
  }
  func grantControl(_ computer: Computer) {
    computer.control = .person
    computer.personSteps = []
    computer.heldInputAt = Date()
    computer.viewClosedAt = computer.watchers > 0 ? nil : Date()
    watchHold(computer)
    // The person may change the screen: no click is aimed at the assistant's last picture.
    computer.driver?.forgetPicture()
    computer.lastUsed = Date()
    if let task = computer.holder { browser?.agentTabs.note(AgentStep(tool: "take_over", label: "You took over Brok's computer"), task: task) }
    RelayOrchestrator.shared?.note("You took over Brok's computer", .user)
  }
  /// The hold ends by itself (`ComputerHold.lapse`): 5 minutes after the person's last input, or 2
  /// after the last view of the screen closed. Checked every few seconds while they hold control.
  private func watchHold(_ computer: Computer) {
    computer.holdWatch?.cancel()
    computer.holdWatch = Task { [weak self, weak computer] in
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: 5_000_000_000)
        guard let self, let computer, computer.control == .person else { return }
        // Brok's Mac asking the person during its own setup is not a hold to time out.
        if computer.place == .macOS, computer.macSetup.needsPerson { continue }
        if let lapse = ComputerHold.lapse(lastInput: computer.heldInputAt, viewClosedAt: computer.viewClosedAt, now: Date()) {
          self.handBack(computer, line: lapse.line)
          return
        }
      }
    }
  }
  /// Hand back: the assistant resumes and its next tool answer carries what the person did.
  /// `line` is the chat's words when the hold ended by itself.
  func handBack(_ computer: Computer, line: String = "You handed Brok's computer back") {
    guard computer.control != .assistant else { return }
    if let mac = computer.machine as? MacVirtualComputer, !mac.isReady {
      computer.control = .assistant
      mac.continueAutomaticSetup()
      return
    }
    // Take over was still waiting for the step to end: the assistant never lost control.
    if computer.control == .pending {
      computer.control = .assistant
      return
    }
    let steps = computer.personSteps
    computer.control = .assistant
    computer.personSteps = []
    computer.driver?.forgetPicture()
    let what = steps.isEmpty ? "looked without changing anything" : Self.summarize(steps)
    computer.steps.handBack(summary: what)
    closeAsk(computer, handedBack: true, browser: browser)
    if let task = computer.holder { browser?.agentTabs.note(AgentStep(tool: "hand_back", label: line), task: task) }
    RelayOrchestrator.shared?.note(line, .user)
    // The holder's run ended under the person's hands: its reset runs now, then the next task in
    // line gets a fresh home and nothing to be told.
    if computer.resetOwed {
      computer.steps = StepGuard()
      Task { await self.settle(computer) }
    }
  }
  private static func summarize(_ steps: [String]) -> String {
    var counts: [(String, Int)] = []
    for step in steps {
      if let i = counts.firstIndex(where: { $0.0 == step }) { counts[i].1 += 1 } else { counts.append((step, 1)) }
    }
    return counts.map { $0.1 > 1 ? "\($0.0) (\($0.1) times)" : $0.0 }.joined(separator: ", ")
  }
  /// The person's own input while they hold control: the driver when it is open, else the helper.
  func personInput(_ computer: Computer, op: String, _ arguments: [String: Any], step: String) {
    guard computer.control == .person, computer.state == .running else { return }
    computer.lastUsed = Date()
    computer.heldInputAt = Date()
    computer.personSteps.append(step)
    Task { _ = try? await self.screenCall(computer, op, arguments, timeout: 60, driver: computer.driver?.isOpen == true) }
  }
  /// The person's own input on the built-in computer's screen, which goes straight into it
  /// (VirtualMachineScreen): only noted, for the Hand back summary and the idle clock.
  func personActed(_ computer: Computer, step: String) {
    guard computer.control == .person else { return }
    computer.lastUsed = Date()
    computer.heldInputAt = Date()
    computer.personSteps.append(step)
  }
  func pause(_ computer: Computer) async {
    guard let machine = computer.machine, computer.state == .running else { return }
    computer.poller?.cancel()
    computer.poller = nil
    // A hosted pause ends the streams anyway: they close first, and new ones open on resume.
    if !machine.capabilities.linksSurvivePause { closeLinks(computer) }
    do {
      try await machine.pause()
      computer.state = .paused
    } catch {
      notice = "Brok's computer could not be paused: " + AgentPrivacy.redact(error.localizedDescription)
    }
  }
  func resume(_ computer: Computer) async {
    notice = nil
    do {
      if computer.place == .macOS {
        guard ComputerPolicy.isEnabled() else { throw BrokError.invalid(ComputerPolicy.offMessage) }
        guard MacRestoreImage.shared.chooseStorage() else { return }
      }
      // Wake is the person's own request, not an unattended tool call. Finish the shared
      // image download first, then boot this computer without requiring a second click.
      if computer.place == .builtIn, !ready(computer) {
        guard ComputerPolicy.isEnabled() else {
          throw BrokError.invalid("Turn on Brok's computer in Settings before setting it up.")
        }
        guard VirtualMachineComputer.supported else { throw BrokError.invalid(VirtualMachinePolicy.unsupported) }
        let image = BuiltInImage.shared
        let network = NetworkMonitor.shared
        if !image.working {
          let decision = BuiltInSetup.decide(
            setsItselfUp: ComputerPolicy.setsItselfUp(), working: false, share: nil, unattended: false,
            failed: image.automaticFailed, online: network.online, metered: network.metered,
            freeBytes: image.freeBytes, requested: true)
          if case .answer(let words) = decision { throw BrokError.invalid(words) }
        }
        await image.setUp()?.value
        // The user may have disabled, removed or moved it during the download.
        guard ComputerPolicy.isEnabled(), computers[computer.id] === computer, computer.place == .builtIn else { return }
        guard image.ready else {
          throw BrokError.invalid(image.lines.last ?? VirtualMachinePolicy.notSetUp)
        }
      }
      try await ensureRunning(computer)
      // Opening a computer is watching it, Brok's Mac too: control passes only on Take control.
      if computer.watchers > 0 { watch(computer, false); watch(computer, true) }
    } catch { notice = error.localizedDescription }
  }
  func pauseIdle() async {
    // A hosted or own computer unused for two days (this launch) is worth a word, once each.
    for (id, computer) in computers
    where [.e2b, .daytona, .ownDesktop, .ownMachine].contains(computer.place)
      && Date().timeIntervalSince(computer.lastUsed) > 2 * 86_400
    {
      RelayOrchestrator.shared?.needsRepair(
        "idle-computer-\(id)",
        "\(computer.place.label) hasn't been used for more than two days. Fix: remove it in Settings if it's no longer needed.")
    }
    // A person-controlled Mac stays awake while its desktop is open. Elsewhere watching is not
    // using: a computer nobody holds sleeps after the idle limit even while a pane
    // shows it (the inspector's Computer tab can stay open for days), and a paid one sleeps even
    // while a task holds it and its screen is shown; any other held computer sleeps only unwatched.
    for computer in computers.values where computer.state == .running
      && !(computer.place == .macOS && computer.macSetup.working)
      && !ComputerPolicy.keepsAwakeWhileViewed(place: computer.place, watchers: computer.watchers,
                                               personHasControl: computer.control == .person)
      && (computer.watchers == 0 || computer.holder == nil || computer.place.capabilities.paid) && !computer.busy
      && !computer.resetting && Date().timeIntervalSince(computer.lastUsed) > ComputerPolicy.idleLimit
      // A detached job is use on a free computer: it runs on until it ends (or its time limit). A
      // paid one pauses with its memory anyway, and the job carries on when it is next woken.
      && (computer.place.capabilities.paid || !computer.jobs.contains(where: \.running))
    {
      // The reset Brok's own chat owes runs before the computer sleeps (at Hand back if the
      // person has control).
      if computer.chatTask != nil, computer.holder == nil {
        computer.chatTask = nil
        computer.resetOwed = true
        await settle(computer)
        // The reset passed the computer to a task in line: it is in use, not idle.
        if computer.holder != nil { continue }
      }
      await pause(computer)
    }
    // A hosted computer still in use says so, or its provider pauses it on its own. One past the
    // idle limit (its pause failed) does not, so the provider's own pause still comes. Signed
    // out, none says so.
    for computer in computers.values
    where computer.state == .running && Date().timeIntervalSince(computer.lastUsed) <= ComputerPolicy.idleLimit {
      await (computer.machine as? HostedComputer)?.keepAlive()
    }
  }
}
