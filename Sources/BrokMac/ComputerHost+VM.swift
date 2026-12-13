import AppKit
import Combine
import CoreServices
import Foundation
import BrokKit

/// The machine behind a computer: the engine and image, the recipe, starting it up, host keys,
/// the helper and driver links, its proxy rules, and screen calls.
extension ComputerHost {
  // MARK: backend and image

  /// Looks for an engine socket and asks it for the image. Safe to call again from Settings.
  func refreshBackend() async {
    let found = DockerSocket.find()
    backend = found
    guard let found else {
      backendProblem = nil
      imageSize = nil
      return
    }
    let engine = DockerEngine(socketPath: found.path)
    do {
      let ping = try await Task.detached { try engine.request("GET", "/_ping", timeout: 5) }.value
      guard ping.ok else { throw DockerError(text: ping.message) }
      backendProblem = nil
      imageSize = await inspectImage(engine)
    } catch {
      backendProblem = error.localizedDescription
      imageSize = nil
    }
  }
  private func inspectImage(_ engine: DockerEngine) async -> Int64? {
    let reply = try? await Task.detached { try engine.request("GET", "/images/\(ComputerPolicy.imageTag)/json", timeout: 10) }.value
    guard let reply, reply.ok else {
      imageStale = false
      return nil
    }
    let labels = (reply.dictionary["Config"] as? [String: Any])?["Labels"] as? [String: Any]
    imageDriverArch = Self.driverArch(image: reply.dictionary, labels: labels)
    imageStale = labels?[ComputerPins.labelKey] as? String != ComputerPins.labelValue
    return (reply.dictionary["Size"] as? NSNumber)?.int64Value
  }
  var imageBuilt: Bool { imageSize != nil }

  /// The build context: Brok's own Dockerfile, helper and start script from the app's resources.
  nonisolated private static func buildContext(_ arch: CuaDriverRelease.Arch?) throws -> Data {
    TarArchive.make(try recipeFiles() + (try arch.map(Self.boxDriverFiles) ?? []))
  }
  /// One file of the computer's recipe from the app's resources, read whole: the helper, the
  /// start script and Cua Driver's files only when they match the pins this build was made with
  /// (ComputerPins.pin(forResource:)), so nothing changed since is copied into any computer.
  nonisolated static func shippedFile(_ name: String, _ kind: String?) throws -> Data {
    guard let url = Bundle.assets.url(forResource: name, withExtension: kind, subdirectory: "Computer") else {
      throw BrokError.invalid("The computer's build files are missing from this copy of Brok.")
    }
    let data = try Data(contentsOf: url)
    if let pin = ComputerPins.pin(forResource: name), ComputerPins.sha256(data) != pin {
      throw BrokError.invalid(ComputerPins.changedCopy)
    }
    return data
  }
  /// Whether this copy of Brok ships Cua Driver (scripts/cua-driver.sh put the pinned binary in
  /// the app's `Computer` resources at build time; a build without it has no driver path).
  nonisolated static var driverShipped: Bool {
    Bundle.assets.url(forResource: CuaDriverRelease.binaryResource, withExtension: nil, subdirectory: "Computer") != nil
  }
  /// Cua Driver's binary, licence and notices for the built-in computer's seed, each checked
  /// against its pin (a changed one throws `ComputerPins.changedCopy`), or nil when this copy
  /// ships no driver. The binary is about 56 MB: call it off the main actor.
  nonisolated static func shippedDriver() throws -> VirtualMachineSeed.DriverFiles? {
    guard driverShipped else { return nil }
    let binary = try shippedFile(CuaDriverRelease.binaryResource, nil)
    let license = try shippedFile(CuaDriverRelease.licenseResource, "txt")
    let notices = try shippedFile(CuaDriverRelease.noticesResource, "md")
    let crateNotices = try shippedFile(CuaDriverRelease.crateNoticesResource, "md")
    return (binary, license, notices, crateNotices)
  }

  /// Builds (or rebuilds) the image from the shipped Dockerfile, showing the engine's lines.
  func buildImage() {
    guard !building, let engine else { return }
    building = true
    buildLines = ["Building Brok's computer. The base image is pinned by digest; the desktop and browser are installed on top at pinned versions from Debian's snapshot archive, then Brok's pinned helper."]
    let cancel = DockerCancel()
    buildCancel = cancel
    Task {
      do {
        let arch = await Task.detached { Self.engineArch(engine) }.value
        let context = try await Task.detached { try Self.buildContext(arch) }.value
        let labels = jsonString(Self.imageLabels(arch))
          .addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        let path = "/build?t=\(ComputerPolicy.imageTag)&dockerfile=Dockerfile&forcerm=1&rm=1&labels=\(labels)"
        /// Written by the build stream inside the detached task, read only after that task ends.
        final class Failure: @unchecked Sendable { var text: String? }
        let failure = Failure()
        let status = try await Task.detached {
          try engine.stream("POST", path, body: context, contentType: "application/x-tar", cancel: cancel) { line in
            let text = (line["stream"] as? String ?? line["status"] as? String ?? "")
              .trimmingCharacters(in: .whitespacesAndNewlines)
            if let error = line["error"] as? String { failure.text = error }
            guard !text.isEmpty else { return }
            Task { @MainActor in
              ComputerHost.shared.buildLines = Array((ComputerHost.shared.buildLines + [text]).suffix(200))
            }
          }
        }.value
        if cancel.isCancelled { throw BrokError.invalid("Cancelled.") }
        if let failed = failure.text { throw BrokError.invalid(failed) }
        guard (200..<300).contains(status) else { throw BrokError.invalid("The engine refused the build (HTTP \(status)).") }
        imageSize = await inspectImage(engine)
        guard imageSize != nil else { throw BrokError.invalid("The build ended but the image is not there.") }
        buildLines.append("Done. Brok's computer is built.")
      } catch {
        buildLines.append(cancel.isCancelled ? "Cancelled. Removing what was built so far." : "Failed: " + error.localizedDescription)
        await removePartialLayers(engine)
        if cancel.isCancelled { buildLines.append("Nothing of the cancelled build is left.") }
      }
      building = false
      buildCancel = nil
    }
  }
  func cancelBuild() { buildCancel?.cancel() }
  /// Layers a cancelled or failed build left behind carry the image's label; only those go.
  private func removePartialLayers(_ engine: DockerEngine) async {
    let prune: [String: [String]] = ["dangling": ["true"], "label": ["\(ComputerPolicy.label)=image"]]
    let filters = jsonString(prune)
      .addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
    _ = try? await Task.detached { try engine.request("POST", "/images/prune?filters=\(filters)", timeout: 60) }.value
  }
  /// Deletes the image after every computer is stopped and removed.
  func deleteImage() async {
    guard let engine else { return }
    for computer in computers.values where computer.place == .docker { await delete(computer) }
    let reply = try? await Task.detached { try engine.request("DELETE", "/images/\(ComputerPolicy.imageTag)?force=true", timeout: 60) }.value
    if let reply, !reply.ok { notice = "The image could not be deleted: " + reply.message }
    imageSize = await inspectImage(engine)
  }

  /// A copy of Brok's recipe (Dockerfile, helper, start script, and Cua Driver for x86_64 when
  /// this copy ships it) in the Library, for E2B's own tool to build the template from, or the
  /// image a Daytona snapshot is made from: those tools write beside the recipe, and the signed
  /// app's own folder must never be written. Older copies are replaced.
  func recipeFolder() -> URL? {
    guard let root else { return nil }
    let folder = root.appendingPathComponent("template", isDirectory: true)
    let fm = FileManager.default
    do {
      // shortcut: E2B and Daytona run x86_64 only, so the recipe carries that driver; add the
      // template's arch here if either offers arm64.
      let files = try Self.recipeFiles() + Self.boxDriverFiles(.amd64)
      try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
      for (name, data, _) in files {
        let target = folder.appendingPathComponent(name)
        try? fm.removeItem(at: target)
        try data.write(to: target, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
      }
      return folder
    } catch {
      notice = "The recipe could not be copied: " + error.localizedDescription
      return nil
    }
  }
  private func macFolder(_ computer: Computer) -> URL? {
    MacRestoreImage.shared.root.flatMap { MacComputerPolicy.directory(root: $0, assistantID: computer.id) }
  }
  /// The computer's backend for where it runs, made once; Docker's needs an engine.
  func machine(for computer: Computer) -> ComputerBackend? {
    guard computer.place != .unavailable else { return nil }
    if let known = computer.machine { return known }
    let made: ComputerBackend
    switch computer.place {
    case .macOS:
      guard let folder = macFolder(computer) else { return nil }
      made = MacVirtualComputer(
        folder: folder, internet: { [weak computer] in computer?.macInternet == true },
        progress: { [weak computer] line in computer?.setupLine = line },
        stopped: { [weak computer] in computer?.state = .stopped },
        admission: { [weak self, weak computer] in
          guard let self, let computer, ComputerPolicy.isEnabled(), computer.control == .assistant,
            computer.place == .macOS,
            let id = computer.holder, let browser = self.browser, let context = browser.tasks[id], !context.finished,
            browser.taskAssistant(id)?.open == true, browser.assistantRefusal(.computer, taskID: id) == nil,
            !browser.readPersonal(task: id) || self.takesPrivateChats(computer)
          else { return nil }
          return context.capability.token
        },
        personAllowed: { [weak computer] in
          guard let computer else { return false }
          return ComputerPolicy.isEnabled() && computer.control == .person && computer.state == .running
        },
        personActed: { [weak self, weak computer] step in
          if let computer { self?.personActed(computer, step: step) }
        },
        setupChanged: { [weak self, weak computer] phase in
          guard let computer else { return }
          computer.macSetup = phase
          // Brok owns account creation and keeps its setup display at full resolution.
          // Guest approvals get the live Mac; tasks wait for the verified connection.
          computer.control = phase.needsPerson ? .person : .assistant
          if phase == .ready { ComputerWindow.closeInitialSetup(computer, showComputer: true) }
          if let mac = computer.machine as? MacVirtualComputer, mac.wantsOnlineBoot {
            Task { @MainActor [weak self] in await self?.bootOnline(computer) }
          }
          // Saved memory with a dead helper, or a helper too old to take this build's update:
          // waiting cannot help, so Brok restarts it once.
          if case .needsPerson = phase, let mac = computer.machine as? MacVirtualComputer,
            (mac.guestSilent && mac.restoredFromSave) || mac.guestOutdated, !mac.restartedForSilence
          {
            mac.restartedForSilence = true
            self?.notice = mac.guestOutdated ? "Restarting Brok’s Mac to finish updating it. Its files are kept."
              : "Restarting Brok’s Mac so it can reconnect. Its files are kept."
            Task { @MainActor [weak self] in await self?.restartMac(computer) }
          }
        })
    case .docker:
      guard engine != nil else { return nil }
      made = DockerComputer(
        assistantID: computer.id, engine: { [weak self] in self?.engine },
        shared: { [weak self, weak computer] in computer.flatMap { self?.sharedPath($0) } },
        driverArch: { [weak self] in self?.imageDriverArch })
    case .builtIn:
      guard let root else { return nil }
      made = VirtualMachineComputer(
        folder: root.appendingPathComponent(computer.id, isDirectory: true), image: { BuiltInImage.shared.base },
        setupRules: setupRules(for: computer), progress: { [weak computer] line in computer?.setupLine = line },
        shared: { [weak self, weak computer] in
          computer.flatMap { self?.sharedPath($0) }.map { URL(fileURLWithPath: $0, isDirectory: true) }
        })
    case .e2b:
      let id = computer.id
      made = E2BComputer(
        sandboxID: computer.hosted.sandboxID, previousID: computer.hosted.checkpointSourceID, createAttempt: computer.hosted.e2bCreateAttempt, spent: computer.hosted.spent, account: .shared,
        saveIDs: { [weak self] current, previous, attempt in
          guard let self, let computer = self.computers[id], let library = self.browser?.library else {
            throw BrokError.invalid("The E2B computer's identity could not be saved.")
          }
          let path = Self.folder + "/state.json"
          let existing = library.load(Saved.self, from: path)
          guard existing != nil || !FileManager.default.fileExists(atPath: library.root.appendingPathComponent(path).path) else {
            throw BrokError.invalid("Brok could not read the saved computer settings.")
          }
          var saved = existing ?? Saved(modes: [:])
          var hosted = computer.hosted
          hosted.sandboxID = current
          hosted.checkpointSourceID = previous
          hosted.e2bCreateAttempt = attempt
          var all = saved.hosted ?? [:]
          all[id] = hosted
          saved.hosted = all
          try library.save(saved, to: path)
          computer.hosted = hosted
        },
        saveSpent: { [weak self] spent in self?.updateHosted(id) { $0.spent = spent } })
    case .unavailable: return nil
    case .ownDesktop, .ownMachine:
      guard let own = computer.own, let link = ownLink(computer) else { return nil }
      if computer.place == .ownMachine {
        made = OwnMachineComputer(
          link: link, helper: { Bundle.assets.url(forResource: "brok-helper", withExtension: "py", subdirectory: "Computer") },
          note: { [weak self] line in self?.notice = line })
      } else {
        let target = own.target.text
        guard let desktop = OwnDesktopComputer(
          assistantID: computer.id, link: link,
          context: { try Self.buildContext(nil) },
          progress: { line in
            // The machine's own build output: shown as plain text, without control characters.
            let shown = String(line.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }.prefix(200).map(Character.init))
            guard !shown.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            Task { @MainActor in ComputerHost.shared.notice = "On \(target): " + AgentPrivacy.redact(shown) }
          },
          caps: { [weak computer] memoryMB, cpus in
            computer?.capsLine = OwnDesktop.capsLine(memoryMB: memoryMB, cpus: cpus, target: target)
          })
        else { return nil }
        made = desktop
      }
    case .daytona:
      let id = computer.id
      made = DaytonaComputer(
        sandboxID: computer.hosted.sandboxID, spent: computer.hosted.spent, account: .shared,
        saveID: { [weak self] sandbox in self?.updateHosted(id) { $0.sandboxID = sandbox } },
        saveSpent: { [weak self] spent in self?.updateHosted(id) { $0.spent = spent } })
    }
    computer.machine = made
    return made
  }
  func assistantName(_ id: String) -> String { RelayOrchestrator.shared?.profileName(id) ?? "An assistant" }
  /// How Brok reaches the person's own machine for this computer, with Brok's known_hosts
  /// file in the Library (`computers/ssh`, 0700).
  func ownLink(_ computer: Computer) -> SSHLink? {
    guard let own = computer.own, let root else { return nil }
    return SSHLink(target: own.target, assistantID: computer.id, folder: root.appendingPathComponent("ssh", isDirectory: true))
  }
  /// The host key the person trusted for this computer's machine, for Settings.
  func trustedKey(_ computer: Computer) -> SSHHostKey? { ownLink(computer)?.storedKey }

  /// Starts the computer if it is not running, then its helper and proxy links. Throws in
  /// plain words when its place is not set up (no engine or image, no provider key). One start-up at a
  /// time per computer: a second caller (a tool call, Resume, Reset, a drop) waits for the first.
  /// `task` is the task that asked, for a hosted computer's first-use card.
  func ensureRunning(_ computer: Computer, task: String? = nil) async throws {
    if computer.place == .unavailable { throw BrokError.invalid(ComputerPlace.unavailableReason) }
    if let starting = computer.starting {
      try await starting.value
      return
    }
    let start = Task { try await self.startUp(computer, task: task) }
    computer.starting = start
    defer { computer.starting = nil }
    try await start.value
  }
  /// The built-in computer isn't set up and something asked for it: on a new install the first
  /// need starts the download (BuiltInSetup). Only an assistant's own task counts as a need; a
  /// start with no task (Resume, a drop) never begins a download by itself. Returns what to say.
  private func setUpBuiltIn(task: String?) -> String {
    let image = BuiltInImage.shared
    let network = NetworkMonitor.shared
    let decision = BuiltInSetup.decide(
      setsItselfUp: ComputerPolicy.setsItselfUp(), working: image.working, share: image.fraction,
      unattended: task.map { browser?.isUnattended(task: $0) ?? true } ?? true, failed: image.automaticFailed,
      online: network.online, metered: network.metered, freeBytes: image.freeBytes)
    switch decision {
    case .answer(let words): return words
    case .start:
      image.setUp(automatic: true)
      return BuiltInSetup.downloading(share: nil)
    }
  }
  private func startUp(_ computer: Computer, task: String?) async throws {
    let machine: ComputerBackend
    switch computer.place {
    case .macOS:
      guard let mac = self.machine(for: computer) as? MacVirtualComputer else {
        throw BrokError.invalid("Set up the virtual Mac from the computer panel first.")
      }
      guard task == nil || mac.isInstalled else {
        throw BrokError.invalid("The virtual Mac needs its one-time setup. Open the computer panel and choose Set up macOS.")
      }
      if !mac.isRunning { computer.state = .starting }
      do {
        _ = try await mac.start()
        computer.lastUsed = Date()
        computer.state = .running
        rememberPlace(computer)
        return
      } catch {
        computer.state = .error(error.localizedDescription)
        throw error
      }
    case .docker:
      // Docker may have started after Brok, or the image been built since the last look.
      if engine == nil || backendProblem != nil || !imageBuilt { await refreshBackend() }
      guard engine != nil else { throw BrokError.invalid(ComputerPolicy.noBackend) }
      if let problem = backendProblem { throw BrokError.invalid("The container engine is not answering: " + problem) }
      guard imageBuilt else { throw BrokError.invalid(ComputerPolicy.noImage) }
      guard let docker = self.machine(for: computer) else { throw BrokError.invalid(ComputerPolicy.noBackend) }
      machine = docker
    case .builtIn:
      guard VirtualMachineComputer.supported else { throw BrokError.invalid(VirtualMachinePolicy.unsupported) }
      guard ready(computer) else { throw BrokError.invalid(setUpBuiltIn(task: task)) }
      guard let builtIn = self.machine(for: computer) else { throw BrokError.invalid(VirtualMachinePolicy.notSetUp) }
      // Set up by a Brok without the boot step that installs the pinned helper: no start can fix
      // it, so it is refused before it starts, and a saved pause stays as it was.
      if let whole = builtIn as? VirtualMachineComputer, whole.isSetUp, !whole.hasBootStep {
        throw BrokError.invalid(ComputerPins.olderBuiltIn)
      }
      machine = builtIn
    case .ownDesktop, .ownMachine:
      guard let own = self.machine(for: computer) as? OwnBackend, let settings = computer.own else {
        throw BrokError.invalid(
          "\(assistantName(computer.id))'s computer is set to run on the user's own machine, but none is connected. The user connects one in Settings › Brok's computer.")
      }
      // Nothing runs there before the person trusted its host key, and, as it is, its helper.
      // A changed key blocks this host only: the task carries on with other hosts (R21).
      if computer.keyChanged { throw Boundary.hostKey(host: own.link.name).blocked }
      try await trustHostKey(computer, own.link, task: task)
      if computer.place == .ownMachine { try await consentInstall(computer, target: settings.target.text, task: task) }
      machine = own
    case .unavailable: throw BrokError.invalid(ComputerPlace.unavailableReason)
    case .e2b, .daytona:
      guard ready(computer), let hosted = self.machine(for: computer) as? HostedComputer else {
        throw BrokError.invalid(HostedCard.noKey(computer.place.label))
      }
      switch HostedNetwork.decide(
        hosted.capabilities, providerInternet: computer.hosted.providerInternet, allowlist: computer.hosted.allowlist,
        listOnly: computer.hosted.listOnly)
      {
      case .refuse(let reason): throw BrokError.invalid(reason)
      case .use(let network): hosted.network = network
      }
      // The provider's own state decides whether this start creates or wakes it, so the schedule
      // rule is checked there too, not only against what Brok last saw.
      let unattended = task.map { browser?.isUnattended(task: $0) ?? true } ?? false
      hosted.mayWake = !unattended || computer.hosted.fromSchedules
      if computer.state != .running { try await consent(computer, network: hosted.network, task: task) }
      machine = hosted
    }
    // A computer whose pins failed in a way only the person can fix (Reset after a new template or
    // snapshot) is not woken again to fail again.
    if let refused = computer.pinsRefused { throw BrokError.invalid(refused) }
    // Every call comes through here; a computer already running was checked when it started.
    let wasRunning = computer.state == .running
    if computer.state != .running && computer.state != .paused { computer.state = .starting }
    do {
      let fresh = try await machine.start()
      // Owed from the moment a new computer exists, so no path that fails after this (the pins,
      // the links, the probe) leaves it to be used later with an empty home in place of the checkpoint.
      if fresh && machine.capabilities.resetMakesNew { computer.restoreOwed = true }
      // What Brok copied in is the build it pins, or nothing of the assistant's runs there.
      if !wasRunning { try await checkPins(machine, computer, fresh: fresh) }
      if try await ensureLinks(machine, computer) { try await proveSealed(machine, computer, fresh: fresh) }
      // A hosted computer made new (first use, or after a reset) starts from the checkpoint.
      let e2b = machine as? E2BComputer
      if (fresh || computer.restoreOwed || e2b?.previousID != nil) && machine.capabilities.resetMakesNew {
        computer.restoreOwed = true
        do {
          try await restoreCheckpoint(machine, computer)
        } catch {
          // Keep a failed E2B replacement paused for another attempt with the same ID.
          closeLinks(computer)
          if let e2b, e2b.previousID != nil || e2b.createAttempt != nil { try? await e2b.pause() } else { try? await machine.restart() }
          throw error
        }
        try await e2b?.finishReplacement()
        computer.restoreOwed = false
      }
      computer.state = .running
      computer.setupLine = nil
      rememberPlace(computer)
      computer.keyChanged = false
      // Jobs from before a pause or a relaunch are looked at again now that the computer runs.
      watchJobs(computer)
    } catch {
      computer.setupLine = nil
      if (error as? OwnLinkError)?.failure == .keyChanged { computer.keyChanged = true }
      computer.state = .error(error.localizedDescription)
      throw BrokError.invalid("Brok's computer could not start: " + error.localizedDescription)
    }
  }
  /// A place chosen by default is kept once a computer started there, so finding Docker later
  /// never moves it.
  private func rememberPlace(_ computer: Computer) {
    guard !computer.placeKept else { return }
    computer.placeKept = true
    let place = computer.place
    updateSaved { saved in
      var all = saved.places ?? [:]
      all[computer.id] = place
      saved.places = all
    }
  }

  /// The pinned runtime (ComputerPins): every start reads the SHA-256 of each file Brok copied in
  /// (the helper, and the start script where the recipe's image has one) with the computer's own
  /// python3 and refuses the start when one is not this build's. The built-in computer restored
  /// from a saved pause runs the helper of its last boot, so it gets one fresh boot first: its boot
  /// installs the helper from the seed disk Brok writes before each start (one set up before that
  /// boot step is refused in `startUp` before it starts).
  private func checkPins(_ machine: ComputerBackend, _ computer: Computer, fresh: Bool) async throws {
    guard var refusal = try await pinRefusal(machine, computer) else { return }
    if computer.place == .builtIn {
      closeLinks(computer)
      endJobs(computer, .reset)
      try await machine.restart()
      _ = try await machine.start()
      guard let again = try await pinRefusal(machine, computer) else { return }
      refusal = again
      computer.pinsRefused = again
    }
    // Nothing runs there unchecked: the computer goes off. A hosted one made in this start is
    // deleted (its restore is already owed); an older one pauses, since a reset there would delete
    // it, and stays refused until the person resets it from a new template or snapshot.
    closeLinks(computer)
    if fresh || !machine.capabilities.resetMakesNew {
      try? await machine.restart()
    } else {
      try? await machine.pause()
      computer.pinsRefused = refusal
    }
    throw BrokError.invalid(refusal)
  }
  private func pinRefusal(_ machine: ComputerBackend, _ computer: Computer) async throws -> String? {
    computer.carriesDriver = false
    let place = computer.place, files = Self.pinnedFiles(machine, place)
    final class Listing: @unchecked Sendable {
      let lock = NSLock()
      var data = Data()
    }
    let listing = Listing()
    _ = try await machine.runOnce(ComputerPins.checkCommand(ComputerPins.checked(files, place: place)), input: nil) { piece in
      listing.lock.lock()
      if listing.data.count < 8_192 { listing.data.append(piece) }
      listing.lock.unlock()
    }
    let text = listing.lock.withLock { String(decoding: listing.data, as: UTF8.self) }
    computer.carriesDriver = ComputerPins.carriesDriver(listing: text)
    return ComputerPins.refusal(listing: text, files: files, place: place)
  }

  /// The first connection to the person's own machine: its host key is fetched without signing in
  /// (SSHLink.scan) and its fingerprint shown on a person-only card (`hostKey`: never Autopilot,
  /// refused when nobody is there). Only Trust writes it to Brok's known_hosts file; from then on
  /// ssh refuses any other key, and nothing replaces the stored one without the same card.
  private func trustHostKey(_ computer: Computer, _ link: SSHLink, task: String?) async throws {
    // This Mac is never the person's own machine, also for a key trusted before this check.
    let thisMac = ThisMacHostKeys.keys()
    if let stored = link.storedKey, thisMac.contains(stored) { throw BrokError.invalid(ThisMacHostKeys.refusal) }
    guard link.storedKey == nil else { return }
    let key = try await link.scan()
    if thisMac.contains(key) { throw BrokError.invalid(ThisMacHostKeys.refusal) }
    try await askPerson(
      .hostKey, OwnCard.hostKeyTitle(target: link.name), OwnCard.hostKeyDetail(target: link.name, key: key, was: nil),
      button: "Trust", declined: OwnCard.declinedKey, task: task)
    try link.store(key)
    computer.keyChanged = false
  }
  /// Settings' Check the New Key: the key the machine shows now, against the one the person
  /// trusted; a different one goes on the same card with both fingerprints, and only Trust
  /// replaces it.
  func checkNewKey(_ computer: Computer) async {
    guard let own = machine(for: computer) as? OwnBackend else { return }
    let link = own.link
    do {
      let key = try await link.scan()
      if ThisMacHostKeys.keys().contains(key) { throw BrokError.invalid(ThisMacHostKeys.refusal) }
      let check = SSHHostKeys.compare(stored: link.storedKey.map { [$0] } ?? [], offered: key)
      guard check != .same else {
        computer.keyChanged = false
        notice = "\(link.name) shows the host key you trusted."
        return
      }
      var was: String?
      if case .changed(let old) = check { was = old }
      try await askPerson(
        .hostKey, OwnCard.hostKeyTitle(target: link.name), OwnCard.hostKeyDetail(target: link.name, key: key, was: was),
        button: "Trust", declined: OwnCard.declinedKey, task: nil)
      try link.store(key)
      computer.keyChanged = false
      notice = "Brok trusts \(link.name)'s host key \(key.fingerprint)."
    } catch {
      notice = AgentPrivacy.redact(error.localizedDescription)
    }
  }
  /// The helper's install card for the person's own machine as it is: every file and its path
  /// (OwnHelperManifest), once per wording. `ownInstall` is person-only: it asks, except in a task
  /// at Proactive.
  private func consentInstall(_ computer: Computer, target: String, task: String?) async throws {
    let detail = OwnHelperManifest.cardDetail(target: target)
    guard computer.own?.acceptedInstall != detail else { return }
    let asked = try await askPerson(
      .ownInstall, OwnHelperManifest.cardTitle(target: target), detail, button: "Install", declined: OwnCard.declinedInstall,
      task: task)
    if asked { updateOwn(computer.id) { $0?.acceptedInstall = detail } }
  }
  /// One person-only card (ApprovalDoor.answer, then confirmAnswer): in the task's thread, or
  /// Brok's chat when the person started it from Settings. Throws unless the answer is yes; with
  /// `refused` when the gate refuses (nobody is there). False when a task at Proactive runs it
  /// with no card: then nobody said yes, so nothing records the card as accepted.
  @discardableResult
  func askPerson(
    _ effect: ApprovalGate.Effect, _ title: String, _ detail: String, button: String, declined: String,
    refused: String = OwnCard.needsPerson, task: String?
  ) async throws -> Bool {
    let relay = task.flatMap { id in browser?.relayTask(id, browser?.tasks[id]) } ?? RelayOrchestrator.shared
    let unattended = task.map { browser?.isUnattended(task: $0) ?? true } ?? false
    let today = RelayOrchestrator.standing(relay, present: !unattended)
    let standing = task.flatMap { id in browser?.standing(task: id, else: today) } ?? today
    let decision = try ApprovalDoor.answer(
      .init(.effect(effect), standing, taskID: task),
      facts: .init(
        secureField: false, botCheck: false, pays: .no, covered: false, path: nil, hostKeyChanged: nil,
        runsAnything: false, ref: "")
    ).decision()
    if decision == .auto { return false }
    guard let relay else { throw BrokError.invalid(refused) }
    let thread = task.flatMap { browser?.threadID(forTask: $0) } ?? relay.threadID
    let human = await relay.confirmAnswer(title, detail, button: button, thread: thread, effect: effect)
    guard human == .yes else { throw BrokError.invalid(human == .no ? declined : ActionAdmission.needsPerson) }
    return true
  }

  /// The first-use card of a hosted computer: once per assistant and per card wording (a new
  /// internet setting asks again). `hostedStart` follows the level: no card at Allow all and
  /// Auto, a card at Manual, deferred when nobody is there.
  private func consent(_ computer: Computer, network: HostedNetwork, task: String?) async throws {
    let provider = computer.place.label
    let detail = HostedCard.detail(place: computer.place, network: network)
    guard computer.hosted.acceptedCard != detail else { return }
    let asked = try await askPerson(
      .hostedStart, HostedCard.title(assistant: assistantName(computer.id), provider: provider), detail, button: "Start",
      declined: HostedCard.declined(provider), refused: HostedCard.needsPerson(provider), task: task)
    if asked { updateHosted(computer.id) { $0.acceptedCard = detail } }
  }

  /// The helper and the proxy shim, each a command kept open as a stream. Waits until the
  /// desktop inside says it is ready. A computer on its own internet (a hosted one on its
  /// provider's, the person's own machine as it is) has no shim: nothing of its traffic comes
  /// through this Mac.
  /// True when it opened a new helper.
  @discardableResult
  private func ensureLinks(_ machine: ComputerBackend, _ computer: Computer) async throws -> Bool {
    let hosted = machine as? HostedComputer
    var opened = false
    if let hosted, computer.helper.isOpen, computer.linksNetwork != hosted.network { closeLinks(computer) }
    if !computer.helper.isOpen {
      let helper = HelperChannel()
      helper.onEnd = { [weak computer] in
        Task { @MainActor in
          guard let computer, computer.state == .running else { return }
          computer.state = .stopped
        }
      }
      helper.attach(try await machine.openStream(machine.helperCommand, stdin: true, onStdout: helper.sink, onEnd: helper.ender))
      computer.helper = helper
      computer.linksNetwork = hosted?.network
      // The desktop takes a few seconds on first start; the helper answers once X is up. A link
      // that ended, or a helper that says why it cannot see a desktop, fails at once.
      var ready = false
      for _ in 0..<60 where !ready {
        guard helper.isOpen else {
          let why = helper.stderrLines.last { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? "no reason was given"
          throw BrokError.invalid("The link to the computer's helper closed: " + AgentPrivacy.redact(String(why.prefix(200))))
        }
        if let answer = try? await helper.call("ping", timeout: 5) {
          if answer["ready"] as? Bool == true {
            ready = true
            continue
          }
          if let why = answer["why"] as? String { throw BrokError.invalid(AgentPrivacy.redact(String(why.prefix(400)))) }
        }
        try? await Task.sleep(nanoseconds: 500_000_000)
      }
      guard ready else { throw BrokError.invalid("The desktop inside did not come up in time.") }
      opened = true
    }
    let throughThisMac = hosted.map { $0.network.usesProxy } ?? machine.capabilities.carriesProxy
    if throughThisMac, computer.proxy?.isOpen != true {
      let mux = ProxyMux(rules: proxyRules(for: computer))
      mux.attach(try await machine.openStream(["python3", "-I", "/opt/brok/helper.py", "--proxy"], stdin: true, onStdout: mux.sink, onEnd: mux.ender))
      computer.proxy = mux
      try await proveProxyPort(computer)
    }
    _ = try? await shellLink(computer)  // the desktop's terminals get their shells through it
    return opened
  }

  /// A hosted computer whose provider says its own internet is off proves it from inside, each
  /// time its helper starts: a direct connection that gets through (or a probe that cannot run)
  /// deletes a new computer and pauses an older one, and it is not used. The probe runs inside the
  /// untrusted computer, so it is trusted only as a check on a computer whose block Brok did not
  /// just change (Daytona never moves one in place to through this Mac; a Reset makes a new one).
  /// A new Daytona computer held to a list proves the same way that sites off the list
  /// (`HostedNetwork.canaries`) are out of reach; only a new one, before the checkpoint restore
  /// and any agent code, since a process inside could forge the answer on an older one.
  private func proveSealed(_ machine: ComputerBackend, _ computer: Computer, fresh: Bool) async throws {
    guard let hosted = machine as? HostedComputer else { return }
    var args: [String: Any] = [:]
    switch hosted.network {
    case .throughThisMac: break
    case .provider(let allow):
      guard fresh, computer.place == .daytona else { return }
      args["hosts"] = HostedNetwork.canaries(off: allow)
    case .providerOpen: return
    }
    let probe = try? await computer.helper.call("direct", args, timeout: 30)
    // A helper that ignored the hosts it was given checked something else: as good as none.
    let checkedAll = (args["hosts"] as? [String]).map { probe?["checked"] as? Int == $0.count } ?? true
    guard probe?["open"] as? Bool == false, checkedAll else {
      closeLinks(computer)
      if fresh { try? await machine.restart() } else { try? await machine.pause() }
      let provider = computer.place.label
      throw BrokError.invalid(
        probe == nil || !checkedAll ? HostedCard.oldHelper(provider)
          : hosted.network == .throughThisMac ? HostedCard.notSealed(provider) : HostedCard.notHeld(provider))
    }
  }

  /// Ends the helper, proxy and driver streams; their end must not mark the computer stopped.
  func closeLinks(_ computer: Computer) {
    computer.helper.onEnd = nil
    computer.helper.close()
    computer.shell?.close()
    computer.proxy?.close()
    computer.helper = HelperChannel()
    (computer.shell, computer.proxy) = (nil, nil)
    computer.driverOpening?.cancel()
    computer.driverOpening = nil
    computer.driver?.close()
    computer.driver = nil
  }

  /// The proxy's rules for one computer: the person's site rules, the assistant's own Never sites
  /// and the computer's list of sites (Only these sites) before the lookup, and every host logged
  /// to the holding task's step timeline with the reason of any refusal.
  private func proxyRules(for computer: Computer) -> ComputerProxy.Rules {
    let assistantID = computer.id
    let facts = computer.facts
    return ComputerProxy.Rules(
      hostRefusal: { host, port in
        let known = facts.current
        return ComputerNetworkPolicy.hostRefusal(
          host, port: port, assistantNever: known.never, assistant: known.name, sites: known.sites)
      },
      log: { host, refusal in
        Task { @MainActor in ComputerHost.shared.logHost(host, refusal: refusal, computer: assistantID) }
      })
  }
  /// The proxy's rules while a built-in computer is set up: Debian's package archive only, then the same
  /// site rules and private-range refusals as ever, every host logged.
  private func setupRules(for computer: Computer) -> ComputerProxy.Rules {
    let assistantID = computer.id
    return ComputerProxy.Rules(
      hostRefusal: { host, port in
        VirtualMachinePolicy.setupRefusal(host, port: port) ?? ComputerNetworkPolicy.hostRefusal(host, port: port)
      },
      log: { host, refusal in
        Task { @MainActor in ComputerHost.shared.logHost(host, refusal: refusal, computer: assistantID) }
      })
  }
  private func logHost(_ raw: String, refusal: String?, computer id: String) {
    guard let computer = computers[id] else { return }
    // The name the computer sent, shown only when it is a plain host: a NUL or other odd
    // characters never reach the timeline or the panel.
    let name = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]."))
    let host = ComputerNetworkPolicy.plainHost(name) ? String(name.prefix(253)) : "a malformed address"
    computer.hosts = Array((computer.hosts + [HostLine(host: host, refusal: refusal)]).suffix(40))
    guard let task = computer.holder, let browser else { return }
    // Each host once per task; every refusal is written, so the person sees what was stopped.
    guard refusal != nil || computer.notedHosts.insert(host).inserted else { return }
    var step = AgentStep(tool: "computer_net", label: "Reached \(host) from Brok's computer")
    if let refusal {
      step.label = "Brok's computer tried \(host)"
      step.failed = refusal
    }
    browser.agentTabs.note(step, task: task)
  }

  /// Screen and input: Cua Driver where the computer carries it (DriverScreen), else the backend's
  /// own calls where it has them (Daytona's, NativeScreen), otherwise the helper's ops of the same
  /// names over its stream.
  /// `driver: false` keeps Cua Driver out (the live view's poller: its picture binds no click).
  func screenCall(_ computer: Computer, _ op: String, _ arguments: [String: Any] = [:], timeout: Int = 30, driver: Bool = true)
    async throws -> [String: Any]
  {
    if driver, let screen = try await driverScreen(computer) { return try await screen.screen(op, arguments) }
    // A picture of a computer that carries Cua Driver is only ever a masked one (DriverScreen.look).
    if driver, op == "screenshot", computer.carriesDriver, computer.machine?.driverCommand != nil { throw BrokError.invalid(Self.noPicture) }
    if let native = computer.machine as? NativeScreen { return try await native.screen(op, arguments) }
    return try await computer.helper.call(op, arguments, timeout: timeout)
  }
  /// The rule a screen picture from this computer meets (ScreenPicture.rule): Cua Driver's may
  /// be smaller than the screen.
  func pictureRule(_ computer: Computer) -> ScreenPicture.Rule {
    ScreenPicture.rule(isolated: computer.place.capabilities.isolated, driver: computer.driver?.isOpen == true)
  }

  /// A hosted computer's cost as its provider reports it, for Settings (ReportsUsage).
  func refreshUsage(_ computer: Computer) async {
    guard computer.place.capabilities.paid, computer.hosted.sandboxID != nil else { return }
    await (machine(for: computer) as? ReportsUsage)?.refreshUsage()
  }
}
