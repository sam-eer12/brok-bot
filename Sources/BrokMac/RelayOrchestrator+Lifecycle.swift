import AppKit
import Combine
import CoreGraphics
import BrokKit

/// Relay's start, its saved state and how it is read back, its clock, the kill switch, and its release.
extension RelayOrchestrator {
  /// Once per install, before anything reads them: explicit values for what the old on/off switch
  /// used to hold back (AssistantMigration), then the move to Allow all (AllowAllMigration),
  /// whose level before it returns when there was one. Never in previews or checks.
  static func migrate(agent: AgentModel, browser: BrowserModel) -> ApprovalLevel? {
    guard persists else { return nil }
    let root = browser.library.root
    _ = ActionClickDefault.apply()
    PairingGrantReset.migrateOnce(root: root, defaults: .standard)
    AssistantMigration.run(
      .standard, gates: GateSettings.shared,
      freshInstall: {
        let files = FileManager.default
        let profiles = root.appendingPathComponent("relay/profiles", isDirectory: true)
        let saved = files.fileExists(atPath: root.appendingPathComponent("relay/state.json").path)
          || ((try? files.contentsOfDirectory(atPath: profiles.path)) ?? []).contains {
            files.fileExists(atPath: profiles.appendingPathComponent($0 + "/state.json").path)
          }
        return AssistantMigration.isFreshInstall(
          needsFirstRun: SetupProgress.needsFirstRun(), savedConversations: agent.conversations.count,
          assistantStateExists: saved)
      },
      canRunBuiltIn: VirtualMachineComputer.supported && VirtualMachineComputer.entitled,
      clearOutsideAgentAsks: { OutsideAgents.clearRelayGrants(root: root) },
      pauseRequestsAndWatches: {
        // Before init loads them: stored requests and alerts never ran while the assistant was
        // off, so they wait in Settings › Brok as paused until the user resumes them.
        let library = browser.library
        if let stored = library.load([RelayReminder].self, from: "relay/reminders.json") {
          let paused = AssistantMigration.pausing(stored)
          if paused != stored { try? library.save(paused, to: "relay/reminders.json") }
        }
        if let stored = library.load([RelayWatch].self, from: "relay/watches.json") {
          let paused = AssistantMigration.pausing(stored)
          if paused != stored { try? library.save(paused, to: "relay/watches.json") }
        }
      },
      turnOnBriefing: {
        let library = browser.library
        var stored = library.load([RelayReminder].self, from: "relay/reminders.json") ?? []
        guard !stored.contains(where: { $0.id == RelayBriefing.reminderID }) else { return }
        stored.append(RelayReminder(
          id: RelayBriefing.reminderID, text: RelayBriefing.text, due: RelayUnattended.nextMorning(after: Date()),
          repeats: .daily, action: true))
        try? library.save(stored, to: "relay/reminders.json")
      })
    // Brok keeps Smart Trust (ApprovalLevel.newInstallDefault): no install is moved to Allow all.
    return nil
  }

  /// Reads one Relay state file. A file that is there and does not decode is listed in `aside`,
  /// so the person is told once (`keptAside`) and no save writes over it (SPEC I13).
  static func read<T: Decodable>(_ type: T.Type, _ path: String, _ library: Library, _ aside: inout [String])
    -> T?
  {
    switch library.loadGuarded(type, from: path) {
    case .missing: return nil
    case .loaded(let value): return value
    case .unreadable:
      aside.append(path)
      return nil
    }
  }
  /// Reads one Relay state file after launch, as `read` does, and tells the person at once.
  func readState<T: Decodable>(_ type: T.Type, _ path: String) -> T? {
    var aside: [String] = []
    let value = Self.read(type, path, browser.library, &aside)
    keptAside(aside)
    return value
  }
  /// Keeps each unreadable Relay state file from being written (`persist`) and tells the person
  /// once, in plain words.
  func keptAside(_ aside: [String]) {
    for path in aside where !unwritable.contains(path) {
      unwritable.insert(path)
      let words = RelayStateFile.words(for: path)
      note(words, .auto)
      lastError = words
    }
  }
  /// The file `path` did not decode at launch, so nothing changes it (`persist` refuses).
  func isUnreadable(_ path: String) -> Bool { unwritable.contains(path) }

  func startClock() {
    clock = Task { [weak self] in
      while !Task.isCancelled {
        // Each step keeps its own pause check (Stop Everything holds them until resumed).
        // The clock stays on when Relay is switched off so an unanswered approval still becomes a no.
        self?.tick()
        self?.checkWatches()
        self?.tidyIfDue()
        self?.speakFirst()
        // What Brok knows about the person, kept current from their AI chats each week.
        if let self, RelayOrchestrator.persists, !state.paused { GetToKnow.runIfDue(self) }
        self?.releaseProactiveNotices()
        // Proposal cards, late answers, host messages and removed links (RelayAssistantTools.swift).
        self?.sweepAssistantWork()
        // Owned links run whether or not ⌥Space is on; Settings' hooks follow their switch.
        self?.runHookServer()
        try? await Task.sleep(nanoseconds: 15_000_000_000)
      }
    }
  }

  /// Isolated fixtures exercise the ordinary approval UI without running unrelated reminders,
  /// watches, or webhooks. Only the validated fixture library's shared Relay may be suspended.
  func suspendForFixtureApprovals() throws -> () -> Void {
    guard FixtureApprovals.isAllowed(root: browser.library.root), Self.shared === self,
      held.isEmpty, checking.isEmpty, approvals.isEmpty, !consentWaiting, questionForms.isEmpty
    else { throw BrokError.invalid("Fixture approvals need an idle isolated Relay.") }
    #if DEBUG
    guard confirmOverride == nil else { throw BrokError.invalid("Fixture approvals require the real approval cards.") }
    #endif
    let wasPaused = state.paused
    let hadClock = clock != nil
    let hadServer = hookServer != nil
    state.paused = true
    clock?.cancel()
    clock = nil
    heldTick?.cancel()
    heldTick = nil
    usageTick?.cancel()
    usageTick = nil
    hookServer?.stop()
    hookServer = nil
    return { [weak self] in
      guard let self, Self.shared === self, FixtureApprovals.isAllowed(root: self.browser.library.root) else { return }
      self.state.paused = wasPaused
      self.scheduleHeldTick()
      self.scheduleUsageTick()
      if hadClock { self.startClock() }
      if hadServer { self.runHookServer() }
    }
  }

  /// Release only the Relay that the fixture created. Browser tasks and hub runs belong to
  /// their callers; releasing an approval host must not revoke a stress driver's accepted task.
  static func releaseFixtureRelay(_ relay: RelayOrchestrator) {
    guard FixtureApprovals.isAllowed(root: relay.browser.library.root) else { return }
    release(relay)
  }
  #if DEBUG
  /// Checks end the Relay they started on a throwaway library, so the next suite can start one.
  static func releaseForChecks(_ relay: RelayOrchestrator) { release(relay) }
  #endif
  private static func release(_ relay: RelayOrchestrator) {
    guard shared === relay else { return }
    relay.clock?.cancel()
    relay.clock = nil
    relay.capture?.cancel()
    relay.capture = nil
    relay.heldTick?.cancel()
    relay.heldTick = nil
    relay.usageTick?.cancel()
    relay.usageTick = nil
    relay.heldWatch?.cancel()
    relay.heldWatch = nil
    relay.hookServer?.stop()
    relay.hookServer = nil
    shared = nil
  }

  // MARK: kill switch

  /// Stops Relay's turn and every run it started; `pause` also holds its scheduled requests
  /// until the user sends Relay a message (the kill switch).
  func stopEverything(pause: Bool) {
    research.pauseAll()
    cancelWelcome(suppress: true)
    BrokChatSetup.shared.cancelPending(self)
    frames.unbindPage(nil)
    turnBrief = nil
    dropPending()
    // Queued and running scheduled turns end in the work ledger too, so none comes back at the
    // next launch; a write still landing is dropped when it lands (`workEpoch`).
    workEpoch += 1
    interruptedWork = nil
    oneTimeGrants = []
    for turn in scheduledQueue { dropWork(turn, note: "Stop Everything removed it before it ran.") }
    scheduledQueue = []
    if let active = activeScheduled { failWork(active, note: "Stop Everything stopped it.") }
    activeScheduled = nil
    if sending { cancelTurn = true }
    if let owner = ownerRun, let other = agent.hub.run(for: owner.thread) { agent.hub.stop(other) }
    ownerRun = nil
    ownerPersona = nil
    capture?.cancel()
    capture = nil
    if let run { agent.hub.stop(run) }
    for run in childRuns where run.isActive { agent.hub.stop(run) }
    stopHandoffs()
    // Light asks stop too (RelayAsks.swift); link turns are scheduled turns, so their ledger
    // rows ended above.
    stopAsks()
    for approval in approvals { approval.answer(.no) }
    approvals = []
    // An approval that moved to an alert is declined too.
    MacApproval.declineAll()
    finishConsent(proceed: false)
    if pause {
      if !state.paused { stoppedSince = Date() }
      state.paused = true
      stopNotice = .everything
      save()
    }
  }
  func resume() {
    state.paused = false
    if stopNotice == .everything { stopNotice = nil }
    save()
  }
}
