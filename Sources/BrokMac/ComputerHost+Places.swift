import AppKit
import Combine
import CoreServices
import Foundation
import BrokKit

/// Where a computer runs and what it is given: notes, the shared folder, places, sites, memory,
/// the Mac's internet, and the person's own computer.
extension ComputerHost {
  // MARK: notes and the shared folder

  /// The person's notes for an assistant's computer as saved, or nil: none, over the cap, or not a
  /// plain file (a link is not followed). RelayPrompt.volatile reads them through ComputerNotes.prompt.
  func notesText(_ assistantID: String) -> String? {
    guard let root else { return nil }
    let file = root.appendingPathComponent(assistantID + "/" + ComputerNotes.fileName)
    guard let data = SafeFileRead.regularFile(file.path, limit: ComputerNotes.limit + 1), data.count <= ComputerNotes.limit
    else { return nil }
    return String(decoding: data, as: UTF8.self)
  }
  /// Save in the inspector's Computer tab, the only way notes are written: at most
  /// `ComputerNotes.limit` bytes, 0600 in the computer's Library folder (0700); empty notes remove
  /// the file. Returns why they were not saved, or nil.
  func saveNotes(_ raw: String, for computer: Computer) -> String? {
    let text = ComputerNotes.normalized(raw)
    if let refusal = ComputerNotes.refusal(text) { return refusal }
    guard let browser, let root else { return "Brok's Library is not ready." }
    let folder = root.appendingPathComponent(computer.id, isDirectory: true)
    let fm = FileManager.default
    do {
      if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        try? fm.removeItem(at: folder.appendingPathComponent(ComputerNotes.fileName))
        computer.notes = ""
        return nil
      }
      try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
      try browser.library.saveText(text, to: Self.folder + "/" + computer.id + "/" + ComputerNotes.fileName)
      computer.notes = text
      return nil
    } catch {
      return "The notes could not be saved: " + error.localizedDescription
    }
  }

  /// The home folder and the Library in their physical spelling (realpath: the disk's own case,
  /// `/private` kept), as the shared folder's rules compare them.
  private var homePath: String { AgentFileGuard.physicalPath(FileManager.default.homeDirectoryForCurrentUser.path) }
  private var libraryPath: String? { browser.map { AgentFileGuard.physicalPath($0.library.root.path) } }
  /// The folder to mount when this computer starts: the person's pick, only where its place mounts
  /// one, still a folder at the same resolved path (a link put in its place since is not followed)
  /// and still allowed by ComputerSharedFolder's rules; nil otherwise.
  func sharedPath(_ computer: Computer) -> String? {
    guard ComputerSharedFolder.placeRefusal(computer.place) == nil, let path = computer.sharedFolder, let library = libraryPath
    else { return nil }
    var directory: ObjCBool = false
    guard AgentFileGuard.physicalPath(path) == path,
      FileManager.default.fileExists(atPath: path, isDirectory: &directory), directory.boolValue,
      ComputerSharedFolder.refusal(path, home: homePath, library: library) == nil
    else { return nil }
    return path
  }
  /// Share a folder of this Mac with this computer, read-only, or stop sharing it (nil), from the
  /// inspector's Computer tab. Only Docker and the built-in computer mount one; the folder must
  /// pass ComputerSharedFolder's rules; and the person answers a person-only card (`sharedFolder`,
  /// ApprovalDoor.answer then confirmAnswer) that names the folder and says what the assistant can
  /// read. A running computer then restarts, so its next start mounts the change (Docker makes the
  /// container again around the same home volume; the built-in computer boots without its saved
  /// pause); detached jobs end with it.
  func setSharedFolder(_ url: URL?, for computer: Computer) async {
    if let refusal = ComputerSharedFolder.placeRefusal(computer.place) {
      notice = refusal
      return
    }
    guard let library = libraryPath else { return }
    let inUse = "\(assistantName(computer.id))'s computer is in use. Change its shared folder once its tasks are done."
    guard computer.holder == nil, !computer.busy, computer.queue.isEmpty, !computer.resetting else {
      notice = inUse
      return
    }
    var path: String?
    if let url {
      let resolved = AgentFileGuard.physicalPath(url.path)
      var directory: ObjCBool = false
      guard FileManager.default.fileExists(atPath: resolved, isDirectory: &directory), directory.boolValue else {
        notice = "That is not a folder."
        return
      }
      if let refusal = ComputerSharedFolder.refusal(resolved, home: homePath, library: library) {
        notice = refusal
        return
      }
      guard resolved != computer.sharedFolder else { return }
      path = resolved
    } else {
      guard computer.sharedFolder != nil else { return }
    }
    let name = assistantName(computer.id)
    let shown = path ?? computer.sharedFolder ?? ""
    let folderName = URL(fileURLWithPath: shown).lastPathComponent
    // The restart ends running detached jobs; the card says so.
    let jobs = computer.jobs.contains(where: \.running)
    do {
      if path != nil {
        try await askPerson(
          .sharedFolder, ComputerSharedFolder.addTitle(folder: folderName, assistant: name),
          ComputerSharedFolder.addDetail(path: shown, assistant: name, jobs: jobs), button: "Share",
          declined: "The user declined; nothing is shared.", task: nil)
      } else {
        try await askPerson(
          .sharedFolder, ComputerSharedFolder.removeTitle(folder: folderName, assistant: name),
          ComputerSharedFolder.removeDetail(path: shown, assistant: name, jobs: jobs), button: "Stop Sharing",
          declined: "The user declined; the folder is still shared.", task: nil)
      }
    } catch {
      notice = AgentPrivacy.redact(error.localizedDescription)
      return
    }
    // A task may have taken the computer while the card waited: its work is never cut short.
    guard computer.holder == nil, !computer.busy, !computer.resetting else {
      notice = inUse
      return
    }
    recordSharedFolder(path, for: computer)
    await restartForMount(computer)
    notice = path.map { "\(name)'s computer can read \($0) at \(ComputerSharedFolder.mountPoint) from its next start." }
      ?? "\(name)'s computer no longer has \(shown)."
  }
  private func recordSharedFolder(_ path: String?, for computer: Computer) {
    computer.sharedFolder = path
    updateSaved { saved in
      var all = saved.shared ?? [:]
      all[computer.id] = path
      saved.shared = all
    }
  }
  /// The mount is made when a computer starts: one that is on goes off now. Docker stops the
  /// container (its next start makes it again with the new mount; a paused one is made again then
  /// too); the built-in computer stops and drops its saved pause, whose devices no longer match.
  private func restartForMount(_ computer: Computer) async {
    guard computer.state == .running || computer.state == .paused, let machine = computer.machine else { return }
    endJobs(computer, .reset)
    computer.poller?.cancel()
    computer.poller = nil
    closeLinks(computer)
    guard computer.state == .running || computer.place == .builtIn else { return }
    do {
      try await machine.restart()
      computer.state = .stopped
      computer.screen = nil
    } catch {
      notice = "Brok's computer could not restart: " + AgentPrivacy.redact(error.localizedDescription)
    }
  }
  /// A computer that moves, or is deleted, no longer has the folder: no card, since the person
  /// confirmed the move or the Delete.
  func forgetSharedFolder(_ computer: Computer) {
    guard computer.sharedFolder != nil else { return }
    recordSharedFolder(nil, for: computer)
  }

  /// One change to the saved record; the computers not loaded yet keep what they had.
  func updateSaved(_ change: (inout Saved) -> Void) {
    var saved = browser?.library.load(Saved.self, from: Self.folder + "/state.json") ?? Saved(modes: [:])
    change(&saved)
    try? browser?.library.save(saved, to: Self.folder + "/state.json")
  }
  func updateHosted(_ id: String, _ change: (inout HostedSettings) -> Void) {
    guard let computer = computers[id] else { return }
    change(&computer.hosted)
    let hosted = computer.hosted
    updateSaved { saved in
      var all = saved.hosted ?? [:]
      all[id] = hosted
      saved.hosted = all
    }
  }
  /// The own-computer record (nil forgets it).
  func updateOwn(_ id: String, _ change: (inout OwnSettings?) -> Void) {
    guard let computer = computers[id] else { return }
    change(&computer.own)
    let own = computer.own
    updateSaved { saved in
      var all = saved.own ?? [:]
      all[id] = own
      saved.own = all
    }
  }
  /// An own computer's access level (Watch only or Can act), from Settings › Brok's computer.
  func setOwn(_ computer: Computer, _ change: (inout OwnSettings) -> Void) {
    updateOwn(computer.id) { own in
      guard var settings = own else { return }
      change(&settings)
      own = settings
    }
  }
  /// Where an assistant's computer runs, without making its record (RelayOrchestrator.offeredComputer).
  func place(of assistantID: String) -> ComputerPlace {
    if let known = computers[assistantID] { return known.place }
    return browser?.library.load(Saved.self, from: Self.folder + "/state.json")?.places?[assistantID] ?? defaultPlace(assistantID)
  }
  /// Until the person picks (or a start records it): Docker when it is installed, else the
  /// built-in computer, which also stays the place of an assistant that already has one. Docker
  /// counts when it is installed, running or not, or when this assistant has a Docker checkpoint,
  /// so an engine that is not running at launch never moves a computer. An install whose computer
  /// sets itself up goes to the built-in one, which needs nothing from the person; Docker needs its
  /// image built first.
  func defaultPlace(_ assistantID: String) -> ComputerPlace {
    let own = root?.appendingPathComponent(assistantID, isDirectory: true)
    let fm = FileManager.default
    let dockerCheckpoint = own.map { fm.fileExists(atPath: $0.appendingPathComponent("checkpoint.tar").path) } ?? false
    let builtInExists = own.map { fm.fileExists(atPath: $0.appendingPathComponent(VirtualMachinePolicy.diskName).path) } ?? false
    if !dockerCheckpoint, !builtInExists, VirtualMachineComputer.supported { return .macOS }
    return ComputerPlace.defaultPlace(
      dockerFound: (DockerSocket.installed() && !ComputerPolicy.setsItselfUp()) || dockerCheckpoint,
      builtInExists: builtInExists)
  }
  /// The machine's name as the person gave it, or where the computer runs.
  func placeName(_ computer: Computer) -> String { computer.own?.target.text ?? computer.place.label }
  /// A hosted computer's settings from Settings › Brok's computer. A new internet setting is
  /// never left half-applied on a running computer: it pauses, and its next start applies the
  /// setting and has the provider confirm it before anything runs.
  func setHosted(_ computer: Computer, _ change: (inout HostedSettings) -> Void) async {
    let before = computer.hosted
    updateHosted(computer.id, change)
    let after = computer.hosted
    guard before.providerInternet != after.providerInternet || before.allowlist != after.allowlist
      || before.listOnly != after.listOnly,
      computer.place.capabilities.paid
    else { return }
    // A start in flight confirms the old setting: it ends first, then the computer pauses.
    _ = try? await computer.starting?.value
    if computer.state == .running { await pause(computer) }
  }
  /// Whether Only these sites applies: the computer's web traffic goes through Brok's proxy
  /// (Docker, built-in, a desktop on the person's machine, a hosted one through this Mac).
  func sitesApply(_ computer: Computer) -> Bool {
    computer.place.capabilities.carriesProxy && !(computer.place.capabilities.paid && computer.hosted.providerInternet)
  }
  /// Settings › Brok's computer › Only these sites. A change that lets the computer reach more
  /// (the list off, a site added while it is on) waits for the Widening card; one that narrows
  /// applies at once. The proxy meets the new list on its next connection.
  func changeSites(_ computer: Computer, _ edit: ComputerAllowlist.Edit) async {
    guard await allowWidening(computer.sites, edit, computer: computer, provider: nil, limit: ComputerAllowlist.maxSites),
      // Applied to the list as it is now, so a change made while the card waited stays.
      let next = computer.sites.applying(edit)
    else { return }
    computer.sites = next
    computer.facts.update(sites: next)
    let id = computer.id
    updateSaved { saved in
      var all = saved.sites ?? [:]
      all[id] = next
      saved.sites = all
    }
  }
  /// A hosted computer's provider-internet list (HostedRow), under the same Widening rules; the
  /// provider enforces it, so the computer pauses and its next start has the provider confirm it.
  func changeHostedSites(_ computer: Computer, _ edit: ComputerAllowlist.Edit) async {
    guard computer.place.capabilities.paid,
      await allowWidening(computer.hosted.providerList, edit, computer: computer, provider: computer.place.label,
                          limit: HostedNetwork.maxAllow)
    else { return }
    await setHosted(computer) { settings in
      if let next = settings.providerList.applying(edit, limit: HostedNetwork.maxAllow) { settings.providerList = next }
    }
  }
  /// Settings › Brok's computer › Memory (`ComputerPolicy.memoryKey`, the computers on Docker)
  /// and the built-in computer's Memory (`VirtualMachinePolicy.memoryKey`). Raising a cap above
  /// `current`, its value now, asks on the Widening card first; lowering it applies at once.
  func setMemory(_ next: Int, key: String, current: Int, which: String) async {
    if let card = ComputerPolicy.memoryCard(from: current, to: next, which: which) {
      do {
        try await askPerson(
          .widening, card.title, card.detail, button: "Allow", declined: "You kept the memory as it was.",
          refused: "Giving Brok's computer more memory needs the person's answer on a card, and nobody is here to give it.",
          task: nil)
      } catch {
        notice = error.localizedDescription
        return
      }
    }
    GateSettings.shared.set(next, forKey: key)
  }
  /// The Widening card (ApprovalGate `widening`, person-only) for a change that lets a computer
  /// reach more; true when the change may apply: it narrows, or the person allowed it.
  private func allowWidening(
    _ list: ComputerAllowlist, _ edit: ComputerAllowlist.Edit, computer: Computer, provider: String?, limit: Int
  ) async -> Bool {
    guard list.applying(edit, limit: limit) != nil else {
      if case .add(let raw) = edit { notice = list.addProblem(raw, limit: limit) }
      return false
    }
    guard let card = list.card(edit, assistant: assistantName(computer.id), provider: provider, limit: limit) else { return true }
    do {
      try await askPerson(
        .widening, card.title, card.detail, button: "Allow", declined: "You kept the list as it was.",
        refused: "Letting Brok's computer reach more needs the person's answer on a card, and nobody is here to give it.",
        task: nil)
      return true
    } catch {
      notice = error.localizedDescription
      return false
    }
  }
  /// Moves an assistant's computer to another place. The current computer is deleted first
  /// (Settings confirms with what is lost); nothing moves across, and a delete the old place did
  /// not confirm keeps the computer where it is. Leaving the person's own machine also forgets it:
  /// its record and the host key Brok kept for it. True once it moved.
  @discardableResult
  func setPlace(_ place: ComputerPlace, for computer: Computer) async -> Bool {
    guard place != .unavailable else { notice = ComputerPlace.unavailableReason; return false }
    guard place != computer.place else { return true }
    guard !computer.resetting else { notice = "Wait for the checkpoint or reset to finish before moving the computer."; return false }
    if place == .macOS, computer.place == .builtIn { return await useVirtualMac(computer) }
    guard computer.holder == nil, !computer.busy, computer.queue.isEmpty else {
      notice = "\(assistantName(computer.id))'s computer is in use. Move it once its tasks are done."
      return false
    }
    // A computer on Docker is deleted there before it moves, so Docker must be running.
    if computer.place == .docker {
      await refreshBackend()
      guard engine != nil else {
        notice = "Start Docker first, so Brok can delete \(assistantName(computer.id))'s computer there before it moves."
        return false
      }
    }
    let leaving = computer.place
    if leaving == .unavailable {
      dropLocal(computer)
    } else if !(await delete(computer)) { return false }
    if leaving.isOwn { forgetOwnRecord(computer) }
    moved(computer, to: place)
    return true
  }
  /// Changing from the old Linux desktop keeps its disk; a virtual Mac has separate storage.
  @discardableResult func useVirtualMac(_ computer: Computer) async -> Bool {
    guard computer.place == .builtIn, computer.holder == nil, !computer.busy, computer.queue.isEmpty else {
      notice = "Finish the current computer task before switching to macOS."
      return false
    }
    let starting = computer.starting
    starting?.cancel()
    do { try await computer.machine?.pause() }
    catch { notice = error.localizedDescription; return false }
    _ = try? await starting?.value
    closeLinks(computer)
    computer.poller?.cancel(); computer.poller = nil
    computer.screen = nil; computer.setupLine = nil; computer.hasCheckpoint = false
    computer.state = .none
    moved(computer, to: .macOS)
    computer.mode = .keep
    notice = nil
    return true
  }

  /// A real restart of Brok's Mac (no saved memory), for a guest whose helper stopped
  /// answering: the helper starts again when that Mac boots. Its disk and files are kept.
  func restartMac(_ computer: Computer) async {
    guard computer.place == .macOS, computer.holder == nil, !computer.busy, computer.starting == nil else { return }
    do {
      try await (computer.machine as? MacVirtualComputer)?.restart(force: true)
      computer.state = .stopped
      computer.screen = nil
      await resume(computer)
    } catch { notice = "Brok's Mac could not restart: " + AgentPrivacy.redact(error.localizedDescription) }
  }
  /// Setup finished on one of its offline boots while the network is on: one clean restart gives
  /// the first session its network. If it can't run, the Mac is ready offline, online from its next start.
  func bootOnline(_ computer: Computer) async {
    guard computer.place == .macOS, let mac = computer.machine as? MacVirtualComputer, mac.wantsOnlineBoot else { return }
    guard computer.holder == nil, !computer.busy, computer.starting == nil else { mac.readyOffline(); return }
    do { try await mac.restart() } catch { mac.readyOffline(); return }
    computer.state = .stopped
    computer.screen = nil
    await resume(computer)
  }
  /// A chat that read the person's private things may use this computer: their own machine
  /// (every act asks), or Brok's own Mac (part of Brok).
  func takesPrivateChats(_ computer: Computer) -> Bool {
    computer.place == .ownMachine
      || (computer.place == .macOS && MacComputerPolicy.takesPrivateChats(internet: computer.macInternet))
  }
  private func heldPrivate(_ computer: Computer) -> Bool {
    GateSettings.shared.dictionary(forKey: MacComputerPolicy.heldPrivateKey)?[computer.id] as? Bool == true
  }
  func markHeldPrivate(_ computer: Computer) {
    guard !heldPrivate(computer) else { return }
    var values = GateSettings.shared.dictionary(forKey: MacComputerPolicy.heldPrivateKey) ?? [:]
    values[computer.id] = true
    _ = GateSettings.shared.update(values, forKey: MacComputerPolicy.heldPrivateKey)
  }
  func setMacInternet(_ on: Bool, for computer: Computer) async {
    guard computer.place == .macOS, computer.macInternet != on,
      computer.holder == nil, !computer.busy, computer.starting == nil else { return }
    do {
      if on {
        try await askPerson(
          .widening, "Allow the virtual Mac to use the network?",
          "The virtual Mac restarts with Apple's normal networking. It can reach the internet, this Mac and the local network. Brok cannot enforce site lists on this connection. Your files and clipboard stay separate."
            + (heldPrivate(computer) ? MacComputerPolicy.heldPrivateWarning : ""),
          button: "Allow Network", declined: "The virtual Mac stays offline.", task: nil)
      }
      try await computer.machine?.restart()
      var values = GateSettings.shared.dictionary(forKey: MacComputerPolicy.internetKey) ?? [:]
      values[computer.id] = on
      guard GateSettings.shared.update(values, forKey: MacComputerPolicy.internetKey) else {
        throw BrokError.invalid("The virtual Mac's network choice could not be saved.")
      }
      computer.macInternet = on
      computer.state = .stopped
      await resume(computer)
    } catch { notice = error.localizedDescription }
  }
  /// The record and the host key Brok kept for the person's own machine.
  private func forgetOwnRecord(_ computer: Computer) {
    try? ownLink(computer)?.store(nil)
    updateOwn(computer.id) { $0 = nil }
    computer.keyChanged = false
    computer.removeFailed = false
  }
  private func moved(_ computer: Computer, to place: ComputerPlace) {
    // The switch was given for the machine left behind: the next one starts without pictures.
    if computer.keepsStepPictures { setKeepsStepPictures(false, for: computer) }
    // So was the shared folder, which the new place may not even mount.
    forgetSharedFolder(computer)
    // So is an open provider internet: the next place starts held to its list (only narrows).
    if !computer.hosted.listOnly { updateHosted(computer.id) { $0.listOnly = true } }
    computer.place = place
    computer.placeKept = true
    computer.machine = nil
    if place == .macOS { computer.mode = .keep; computer.hasCheckpoint = false }
    updateSaved { saved in
      var all = saved.places ?? [:]
      all[computer.id] = place
      saved.places = all
    }
  }
  /// Forget Without Removing, after a Remove the machine did not confirm (it is gone for good, or
  /// will not connect): Brok drops its record, the host key and what it keeps on this Mac, and
  /// the computer goes back to its default place (`homePlace`). What Brok put on the machine may
  /// stay there (Settings names it, `lossList`).
  func forgetOwn(_ computer: Computer) {
    guard computer.place.isOwn else { return }
    guard computer.holder == nil, !computer.busy, computer.queue.isEmpty else {
      notice = "\(assistantName(computer.id))'s computer is in use. Forget it once its tasks are done."
      return
    }
    computer.poller?.cancel()
    computer.poller = nil
    closeLinks(computer)
    dropLocal(computer)
    forgetOwnRecord(computer)
    moved(computer, to: homePlace(computer))
  }
  /// Where a computer goes when the person's own machine is removed or forgotten: Docker when it
  /// is installed, else the built-in computer (33b's default). This computer's own folder is not
  /// counted: a checkpoint there belongs to the own computer, not to Docker.
  func homePlace(_ computer: Computer) -> ComputerPlace {
    ComputerPlace.defaultPlace(dockerFound: DockerSocket.installed(), builtInExists: false)
  }
  /// Connect your own…: the assistant's computer moves to the person's machine (its current one
  /// is deleted first, as any move), and the first start runs at once, so the host key card (and,
  /// for the machine as it is, the helper's install card) show while the person is here.
  func connectOwn(_ computer: Computer, as place: ComputerPlace, to target: SSHTarget) async {
    guard place.isOwn, !computer.place.isOwn else { return }
    guard await setPlace(place, for: computer) else { return }
    updateOwn(computer.id) { $0 = OwnSettings(target: target) }
    notice = "Connecting to \(target.text)…"
    await resume(computer)
    if computer.state == .running { notice = "\(assistantName(computer.id))'s computer is connected to \(target.text)." }
  }
}
