import AppKit
import Combine
import CoreServices
import Foundation
import BrokKit

/// Brok's computer (ComputerPolicy): one Linux desktop per assistant, in a hardened container
/// started through the local Docker socket (DockerComputer), in a virtual machine Brok runs
/// itself (VirtualMachineComputer, the default without Docker) or, when the person picks it for
/// that assistant, on E2B or Daytona under their own account (E2BComputer, DaytonaComputer,
/// HostedComputer), or on their own computer over SSH (OwnComputer.swift: Brok's container
/// there, or the machine as it is). Every way it is reached only over command streams
/// (ComputerLink), with its web traffic judged by Brok's own proxy (ComputerProxy) unless it uses
/// its own internet (a hosted computer the person gave its provider's, or their own machine as it
/// is, where every act asks). The `computer_*` tools come here from BrowserModel.perform; steps
/// inside the computer need no
/// card, and the three things that cross to this Mac (a file out through the Outbox, text out to
/// the clipboard, a file in by the person's drag) each go through ApprovalDoor.answer and a
/// card. One task holds a computer at a time; the person can watch, take over and hand back.
@MainActor final class ComputerHost: ObservableObject {
  static let shared = ComputerHost()
  static let folder = "computers"

  /// Who may act inside the computer now (ComputerHold.Holder, pure and checked).
  typealias Control = ComputerHold.Holder
  enum State: Equatable {
    case none, starting, running, paused, stopped
    case error(String)
    var label: String {
      switch self {
      case .none: return "Not started"
      case .starting: return "Starting"
      case .running: return "Running"
      case .paused: return "Paused"
      case .stopped: return "Stopped"
      case .error(let text): return "Problem: " + text
      }
    }
  }
  /// What the proxy's threads need about the assistant, kept where they can read it without
  /// the main actor: refreshed on every tool call, and the computer's list of sites on every
  /// change to it, so the next connection meets the new list. Every field is read and written
  /// under `lock`.
  final class ProxyFacts: @unchecked Sendable {
    private let lock = NSLock()
    private var never: [String] = []
    private var name = "this assistant"
    private var sites = ComputerAllowlist()
    func update(never: [String], name: String) {
      lock.lock(); defer { lock.unlock() }
      self.never = never
      self.name = name
    }
    func update(sites: ComputerAllowlist) {
      lock.lock(); defer { lock.unlock() }
      self.sites = sites
    }
    var current: (never: [String], name: String, sites: ComputerAllowlist) {
      lock.lock(); defer { lock.unlock() }
      return (never, name, sites)
    }
  }
  struct HostLine: Identifiable, Equatable {
    var id = UUID()
    var at = Date()
    var host: String
    var refusal: String?
  }

  /// One assistant's computer, as the panel and settings observe it.
  @MainActor final class Computer: ObservableObject, Identifiable {
    let id: String
    @Published var state: State = .none
    @Published var control: Control = .assistant
    @Published var screen: NSImage?
    @Published var holder: String?
    @Published var queue: [String] = []
    @Published var hosts: [HostLine] = []
    @Published var mode: ComputerPolicy.Mode = .throwaway
    @Published var hasCheckpoint = false
    @Published var busy = false
    /// What the built-in computer's first setup or start is doing now; nil otherwise.
    @Published var setupLine: String?
    /// App-owned Mac preparation, distinct from whether the VM is powered on.
    @Published var macSetup = MacSetupPhase.preparing
    /// Its own window (ComputerWindow) is open: the live screen shows there only.
    @Published var inOwnWindow = false
    /// Where it runs (Settings › Brok's computer), and, on a hosted place, its settings and record.
    @Published var place: ComputerPlace = .docker
    /// Apple's normal NAT for the virtual Mac, off until the person accepts its widening card.
    @Published var macInternet = MacComputerPolicy.networkByDefault
    @Published var hosted = HostedSettings()
    /// Settings › Brok's computer › Only these sites: the list Brok's proxy holds it to.
    @Published var sites = ComputerAllowlist()
    /// Settings › Brok's computer › Keep step pictures for this machine: only asked of the
    /// person's own machine used as it is (`showsPersonalScreen`), off until they turn it on.
    @Published var keepsStepPictures = false
    /// `place` is in the saved record (picked, or kept at its first start), not a default.
    var placeKept = false
    /// On the person's own machine: how Brok reaches it and how far the assistant may go there.
    @Published var own: OwnSettings?
    /// This computer's host showed another host key than the one the person trusted, so steps to
    /// this host answer `Boundary.hostKey` until they check the new one (Settings › Brok's
    /// computer). Kept per computer, so other hosts run (R21).
    @Published var keyChanged = false
    /// Remove did not reach the person's own machine: Settings offers Forget Without Removing.
    @Published var removeFailed = false
    /// "Up to 2 GB and 1 CPU on studio": the caps A desktop for Brok runs with there, once known.
    @Published var capsLine: String?
    /// The latest screen picture's size in pixels: always 1280×800 on Brok's own computers; the
    /// person's own machine's helper scales its screen to fit 1280 a side.
    @Published var screenWidth = ComputerPolicy.screenWidth
    @Published var screenHeight = ComputerPolicy.screenHeight
    /// The backend for `place`, made on first use (ComputerHost.machine(for:)).
    var machine: ComputerBackend?
    /// The network a hosted computer's helper was started with: its environment says where the
    /// browser and commands go, so links from another setting are closed and opened again.
    var linksNetwork: HostedNetwork?
    /// A new hosted computer's checkpoint was not put back yet (the restore, or deleting the
    /// computer after it failed, did not finish): the next start restores it, and no checkpoint
    /// is saved over it from the empty home meanwhile.
    var restoreOwed = false
    /// Viewers that want the screen now (panels and the window); polling runs while any does.
    var watchers = 0
    var helper = HelperChannel()
    var shell: HelperChannel?
    var proxy: ProxyMux?
    /// Cua Driver as the screen (DriverScreen), while `CuaDriverPolicy` is on and the built-in
    /// computer carries it; opened on the first screen op, and closed with the other links.
    var driver: DriverScreen?
    var driverOpening: Task<DriverScreen, Error>?
    let facts = ProxyFacts()
    var lastUsed = Date()
    /// What the person did while they had control, told to the assistant at hand back.
    var personSteps: [String] = []
    /// What the model has seen since the screen last changed hands (StepGuard).
    var steps = StepGuard()
    /// The person asked to take control (ComputerHost+Box); screen steps wait while it is open.
    @Published var ask: PersonAsk?
    /// The screen the steps go through: the helper or Cua Driver (ComputerHost+Box).
    @Published var screenPath = ScreenPath.helper
    /// Its last start found this build's pinned Cua Driver inside (ComputerPins.carriesDriver).
    var carriesDriver = false
    /// The person's last input while they hold control, and when the last view of the screen
    /// closed (nil while one shows): `ComputerHold.lapse` ends the hold from these.
    var heldInputAt = Date()
    var viewClosedAt: Date?
    var holdWatch: Task<Void, Never>?
    var poller: Task<Void, Never>?
    /// A start-up in flight; every other caller waits for it instead of starting a second one.
    var starting: Task<Void, Error>?
    /// A Throwaway reset between two tasks: nobody holds the computer while it runs. Published,
    /// as is `resetOwed`, for the waiting line's "being cleared" (ComputerWait).
    @Published var resetting = false
    /// A Throwaway reset is due but waits for Hand back (never under the person's hands); nobody
    /// may hold the computer until it ran.
    @Published var resetOwed = false
    /// When the last owed reset failed; a refused lease retries it at most every 30 seconds.
    var resetFailedAt: Date?
    /// Brok's own chat used this Throwaway computer: its task spans turns, so the reset waits
    /// until that task ends or the computer goes idle.
    var chatTask: String?
    /// Hosts already written to the holding task's steps; refusals are written every time.
    var notedHosts = Set<String>()
    /// A step's picture is on its way from the helper (`picture(after:)`).
    var picturing = false
    /// Detached jobs (`computer_run` with `detach`): running, waiting to be reported, and the last
    /// few that ended; saved in `computers/state.json` so a relaunch still reports them.
    @Published var jobs: [ComputerJob] = []
    /// Polls the running jobs while the computer runs (`watchJobs`).
    var jobWatch: Task<Void, Never>?
    /// The folder on this Mac shared read-only with this computer (its resolved path), if any.
    @Published var sharedFolder: String?
    /// The person's notes for this computer, as saved (`computers/<id>/notes.txt`).
    @Published var notes = ""
    /// A built-in computer whose helper stayed another than the pinned one after a fresh boot: only
    /// setting it up again fixes that, so its starts refuse at once until it is deleted.
    var pinsRefused: String?
    init(id: String) { self.id = id }
  }

  @Published var backend: DockerSocket.Found?
  @Published var backendProblem: String?
  @Published var imageSize: Int64?
  /// The image there was built from other pins than this Brok's (its `brok.computer.pins`
  /// label, ComputerPins): every Docker computer refuses to start until Rebuild.
  @Published var imageStale = false
  /// The arch of the built image when it carries this copy's Cua Driver for it (its label).
  var imageDriverArch: CuaDriverRelease.Arch?
  @Published var buildLines: [String] = []
  @Published var building = false
  @Published private(set) var computers: [String: Computer] = [:]
  @Published var notice: String?
  var buildCancel: DockerCancel?
  weak var browser: BrowserModel?
  weak var hub: AgentHub?
  private var runWatch: AnyCancellable?
  private var taskWatch: AnyCancellable?
  var clock: Task<Void, Never>?
  struct Saved: Codable {
    /// Keep step pictures for this machine, per assistant; absent before step pictures.
    var stepPictures: [String: Bool]?
    var modes: [String: ComputerPolicy.Mode]
    /// Absent in a record from before hosted computers: every computer then runs on Docker.
    var places: [String: ComputerPlace]?
    var hosted: [String: HostedSettings]?
    /// Absent before own computers.
    var own: [String: OwnSettings]?
    /// The read-only shared folder, per assistant; absent before shared folders.
    var shared: [String: String]?
    /// Detached jobs, per assistant; absent before detached jobs.
    var jobs: [String: [ComputerJob]]?
    /// Absent before Only these sites.
    var sites: [String: ComputerAllowlist]?
  }

  var root: URL? { browser?.library.root.appendingPathComponent(Self.folder, isDirectory: true) }
  var engine: DockerEngine? { backend.map { DockerEngine(socketPath: $0.path) } }
  var backendName: String? { backend?.name }

  func attach(_ browser: BrowserModel, hub: AgentHub) {
    self.browser = browser
    self.hub = hub
    if let root {
      try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
      // The Outbox is emptied at launch: a file nobody answered for belongs to no card now.
      try? FileManager.default.removeItem(at: root.appendingPathComponent("outbox"))
      BuiltInImage.shared.attach(folder: root.appendingPathComponent(VirtualMachinePolicy.imageFolderName, isDirectory: true))
    }
    // A computer with a detached job still running or not yet reported is loaded now, so the job's
    // end is still told in its chat after a relaunch (`deliverJobMessages`, from `sweep`).
    for (id, jobs) in browser.library.load(Saved.self, from: Self.folder + "/state.json")?.jobs ?? [:]
    where jobs.contains(where: { $0.running || !$0.reported }) {
      let loaded = computer(for: id)
      // Quit stopped a container (on this Mac, or a desktop on the person's machine) with every
      // process in it: its jobs are already gone, and their message goes now, not at the next Wake.
      if loaded.place == .docker || loaded.place == .ownDesktop { endJobs(loaded, .lost) }
    }
    // Read after the change lands: a published value's sink runs before it is stored.
    runWatch = hub.$runs.sink { [weak self] _ in Task { @MainActor in self?.sweep() } }
    taskWatch = browser.$tasks.sink { [weak self] _ in Task { @MainActor in self?.sweep() } }
    clock = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: 60_000_000_000)
        await self?.pauseIdle()
        // A job's message that waited for a busy chat goes once that chat is idle at a tick.
        self?.deliverJobMessages()
      }
    }
    // The engine is probed only while the switch is on; Settings › Brok's computer probes too.
    if ComputerPolicy.isEnabled() { Task { await refreshBackend() } }
  }

  /// Showing setup is not permission to start a large restore download on a metered path.
  func resumeInitialSetup(_ computer: Computer) async {
    guard ComputerPolicy.isEnabled(), ComputerPolicy.setsItselfUp(), computer.place == .macOS else { return }
    let network = NetworkMonitor.shared
    guard ready(computer) || (network.known && network.online && !network.metered) else { return }
    await resume(computer)
  }

  /// First-run setup waits for the private Mac, without changing existing computer choices.
  func initialMacSetupComputer() -> Computer? {
    guard !RunMode.automated, !RunMode.previewing, !RunMode.stress, root != nil,
      ComputerPolicy.isEnabled(), ComputerPolicy.setsItselfUp(),
      VirtualMachineComputer.supported, VirtualMachineComputer.entitled else { return nil }
    let computer = computer(for: RelayTeam.mainID)
    guard computer.place == .macOS,
      (machine(for: computer) as? MacVirtualComputer)?.hasCompletedSetup != true else { return nil }
    return computer
  }

  // MARK: computers

  func computer(for assistantID: String) -> Computer {
    if let known = computers[assistantID] { return known }
    let computer = Computer(id: assistantID)
    let saved = browser?.library.load(Saved.self, from: Self.folder + "/state.json")
    if let saved {
      computer.mode = saved.modes[assistantID] ?? .throwaway
      computer.hosted = saved.hosted?[assistantID] ?? HostedSettings()
      computer.own = saved.own?[assistantID]
      computer.keepsStepPictures = saved.stepPictures?[assistantID] ?? false
      computer.sharedFolder = saved.shared?[assistantID]
      computer.jobs = saved.jobs?[assistantID] ?? []
      computer.sites = saved.sites?[assistantID] ?? ComputerAllowlist()
    }
    computer.notes = notesText(assistantID) ?? ""
    computer.facts.update(sites: computer.sites)
    let own = root?.appendingPathComponent(assistantID, isDirectory: true)
    let fm = FileManager.default
    computer.placeKept = saved?.places?[assistantID] != nil
    computer.place = saved?.places?[assistantID] ?? defaultPlace(assistantID)
    computer.macInternet = MacComputerPolicy.networkOn(
      stored: GateSettings.shared.dictionary(forKey: MacComputerPolicy.internetKey)?[assistantID] as? Bool)
    if computer.place == .macOS { computer.mode = .keep }
    if computer.place != .macOS, let own {
      computer.hasCheckpoint = fm.fileExists(atPath: own.appendingPathComponent("checkpoint.tar").path)
        || fm.fileExists(atPath: own.appendingPathComponent("checkpoint.img").path)
    }
    computers[assistantID] = computer
    return computer
  }
  func setMode(_ mode: ComputerPolicy.Mode, for computer: Computer) {
    guard computer.place != .macOS, computer.place != .unavailable else { return }
    computer.mode = mode
    updateSaved { $0.modes[computer.id] = mode }
  }
  /// Keep step pictures for this machine (Settings › Brok's computer).
  func setKeepsStepPictures(_ on: Bool, for computer: Computer) {
    computer.keepsStepPictures = on
    updateSaved { saved in
      var all = saved.stepPictures ?? [:]
      all[computer.id] = on
      saved.stepPictures = all
    }
  }
}
