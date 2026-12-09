import AppKit
import BrokKit
import Combine
import SwiftUI

/// What the stage does besides showing a state: a spoken word, a finished or failed job, a
/// preview of a state (look_show).
enum BrokStageEvent {
  case word(Double)
  case done
  case failed
  case preview(String, Double)
}

/// A delegated run, drawn as a satellite while Brok is working.
struct BrokStageJob: Equatable {
  let id: String
  let state: String
}

/// Brok's native stage (docs/ASSET_SPEC.md §2.3). It replaces the WebGL hologram and its
/// WKWebView: state, look, jobs and the voice level live here and a SwiftUI `Canvas` draws them,
/// so there is no web content process and no GPU work while nothing moves. The brand plates
/// (Wallpapers/AgentStates) layer on top once the Brok Bot logo pack lands.
@MainActor final class BrokStageEngine: ObservableObject {
  @Published private(set) var state: RelayLook.State = .idle
  @Published private(set) var look: RelayLook = RelayLook.presets[0]
  @Published private(set) var jobs: [BrokStageJob] = []
  /// Draw for a light background (colored ink instead of light).
  @Published private(set) var light = false
  /// Another stage shows the same thing (the floating panel over the column); this one holds still.
  @Published private(set) var paused = false
  /// The live dictation level, 0...1.
  @Published private(set) var level: Double = 0
  /// A short pulse after a spoken word, a finished or a failed job.
  @Published private(set) var pulse: (kind: BrokStageEvent, at: Date)?
  /// A state shown for a moment (look_show), then back to the real one.
  @Published private(set) var preview: (state: RelayLook.State, until: Date)?
  /// Never fails: there is no renderer to load. Kept for the stage's fallback branch.
  let failed = false
  let ready = true
  var onTap: () -> Void = {}
  /// A steady frame-rate floor (⌥Space's floating stage animates at 60).
  var minFps = 0
  /// Reduced effects: draw the state still.
  var still = false
  private var watches = Set<AnyCancellable>()

  // Hosts: the stages showing this engine. BrokSurface lets an unhosted engine go after a minute.
  private var hostCount = 0
  var hosted: Bool { hostCount > 0 }
  var onHostsChanged: ((Bool) -> Void)?
  func claim() {
    hostCount += 1
    if hostCount == 1 { onHostsChanged?(true) }
  }
  func release() {
    hostCount = max(0, hostCount - 1)
    if hostCount == 0 { onHostsChanged?(false) }
  }

  func update(state: RelayLook.State, look: RelayLook, jobs: [BrokStageJob], light: Bool = false, paused: Bool = false) {
    if self.state != state { self.state = state }
    if self.look != look { self.look = look }
    let capped = Array(jobs.prefix(8))
    if self.jobs != capped { self.jobs = capped }
    if self.light != light { self.light = light }
    if self.paused != paused { self.paused = paused }
  }

  /// Live voice level and events from Brok's panel.
  func attach(_ controller: RelayController) {
    guard watches.isEmpty else { return }
    controller.dictation.meter.$level.combineLatest(controller.dictation.$recording)
      .map { level, recording in recording ? (Double(level) * 20).rounded() / 20 : 0 }
      .removeDuplicates()
      .throttle(for: .milliseconds(66), scheduler: RunLoop.main, latest: true)
      .sink { [weak self] level in self?.level = level }
      .store(in: &watches)
    controller.avatarEvents.receive(on: RunLoop.main).sink { [weak self] event in self?.send(event) }.store(in: &watches)
  }

  func send(_ event: BrokStageEvent) {
    switch event {
    case .preview(let name, let seconds):
      guard let shown = RelayLook.State(rawValue: name) else { return }
      preview = (shown, Date().addingTimeInterval(max(0.5, min(seconds, 10))))
    default:
      pulse = (event, Date())
    }
  }

  /// The state to draw now: a running preview wins.
  func shownState(at date: Date) -> RelayLook.State {
    if let preview, preview.until > date { return preview.state }
    return state
  }

  /// UI previews waited for the WebGL page to draw; native drawing is ready at once.
  static func settle(in window: NSWindow) async {}
  /// UI previews overlaid WebGL frames on an in-process capture; native views render themselves.
  static func frames(in window: NSWindow) async -> (frames: [(NSRect, Data)], restore: () -> Void) {
    ([], {})
  }
}

/// Brok's stage: the panel's hero, its strip while chatting, the column and the look preview in
/// Settings. A tap talks to Brok. `engine`: the window's one engine (BrokSurface); without one the
/// stage makes its own.
struct BrokStageView: View {
  let state: RelayLook.State
  let look: RelayLook
  var jobs: [BrokStageJob] = []
  /// Live voice and events (the panel and column); nil for a preview.
  var controller: RelayController?
  /// Hold still: the floating panel shows the same stage over this one.
  var paused = false
  /// A steady frame-rate floor (⌥Space's floating stage animates at 60).
  var minFps = 0
  /// Floats over other apps (⌥Space): drawn for macOS's appearance, not Brok's own.
  var overOtherApps = false
  var engine: BrokStageEngine? = nil
  var onTap: () -> Void = {}
  @StateObject private var own = OwnStageEngine()

  var body: some View {
    BrokStageBody(
      engine: engine ?? own.engine, state: state, look: look, jobs: jobs, controller: controller,
      paused: paused, minFps: minFps, overOtherApps: overOtherApps, onTap: onTap)
  }
}

@MainActor private final class OwnStageEngine: ObservableObject {
  lazy var engine = BrokStageEngine()
}

private struct BrokStageBody: View {
  @ObservedObject var engine: BrokStageEngine
  let state: RelayLook.State
  let look: RelayLook
  let jobs: [BrokStageJob]
  let controller: RelayController?
  let paused: Bool
  let minFps: Int
  let overOtherApps: Bool
  let onTap: () -> Void
  @Environment(\.brokReducedEffects) private var reducedEffects
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.controlActiveState) private var activeState
  @Environment(\.palette) private var p

  private var moving: Bool {
    !engine.paused && !engine.still && !reduceMotion && activeState != .inactive
      && BrokStageArt.moves(engine.state) || engine.minFps > 0
  }

  var body: some View {
    TimelineView(.animation(minimumInterval: 1.0 / Double(max(engine.minFps, 30)), paused: !moving)) { timeline in
      Canvas { context, size in
        BrokStageArt.draw(
          in: &context, size: size, time: moving ? timeline.date.timeIntervalSinceReferenceDate : 0,
          state: engine.shownState(at: timeline.date), look: engine.look, jobs: engine.jobs,
          level: engine.level, pulse: engine.pulse, now: timeline.date, light: engine.light, accent: p.accent)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .contentShape(Rectangle())
    .onTapGesture { onTap() }
    .onAppear {
      engine.claim()
      sync()
    }
    .onDisappear { engine.release() }
    .onChange(of: state) { sync() }
    .onChange(of: look) { sync() }
    .onChange(of: jobs) { sync() }
    .onChange(of: p.isDark) { sync() }
    .onChange(of: paused) { sync() }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Brok, \(state.title.lowercased())")
    .accessibilityHint("Talks to Brok")
    .accessibilityAddTraits(.isButton)
    .accessibilityAction { onTap() }
  }

  private func sync() {
    engine.still = reducedEffects
    engine.minFps = minFps
    engine.onTap = onTap
    if let controller { engine.attach(controller) }
    let macIsDark: Bool = UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
    let ink: Bool = AppearanceScheme.hologramInk(brokIsDark: p.isDark, macIsDark: macIsDark, overOtherApps: overOtherApps)
    engine.update(state: state, look: look, jobs: jobs, light: ink, paused: paused)
  }
}

/// The stage's drawing: the Brok mark (five tilted rings around a core) moved per state.
/// Placeholder geometry until the Brok Bot logo pack replaces the mark (docs/ASSET_SPEC.md).
enum BrokStageArt {
  static func moves(_ state: RelayLook.State) -> Bool {
    switch state {
    case .error, .dormant: return false
    default: return true
    }
  }

  static func color(_ hex: String?, fallback: Color) -> Color {
    guard let hex, hex.hasPrefix("#"), hex.count == 7, let value = UInt32(hex.dropFirst(), radix: 16) else { return fallback }
    return Color(hex: value)
  }

  // swiftlint:disable:next function_parameter_count
  static func draw(
    in context: inout GraphicsContext, size: CGSize, time: TimeInterval, state: RelayLook.State, look: RelayLook,
    jobs: [BrokStageJob], level: Double, pulse: (kind: BrokStageEvent, at: Date)?, now: Date, light: Bool, accent: Color
  ) {
    let style = look.states[state.rawValue]
    var primary = color(style?.primary ?? look.palette.primary, fallback: accent)
    var rim = color(style?.rim ?? look.palette.rim, fallback: accent)
    switch state {
    case .alert: primary = Color(hex: 0xF5A524); rim = Color(hex: 0xFFD27A)
    case .error: primary = Color(hex: 0xE5484D); rim = Color(hex: 0xFF8A8D)
    case .dormant: primary = primary.opacity(0.35); rim = rim.opacity(0.35)
    default: break
    }
    if light { primary = primary.opacity(0.9) }
    let speed = (style?.speed ?? 1) * look.motion
    let glow = style?.glow ?? 1
    let side = min(size.width, size.height)
    let center = CGPoint(x: size.width / 2, y: size.height / 2)
    let radius = side * 0.34
    let ringCount = max(3, min(look.rings.count, 8))
    let line = max(1, side * CGFloat(look.rings.thickness) * 1.4)

    var breathe = 1.0
    var spin = time * 0.15 * speed
    switch state {
    case .idle: breathe = 1 + 0.025 * sin(time * 1.4 * speed)
    case .listening: breathe = 1 + 0.12 * level
    case .thinking: spin = time * 0.9 * speed
    case .speaking: breathe = 1 + 0.05 * abs(sin(time * 6 * speed))
    case .working: spin = time * 0.45 * speed
    case .alert: breathe = 1 + 0.04 * sin(time * 3)
    case .done: breathe = 1.08
    case .error, .dormant: spin = 0
    }
    if let pulse {
      let age = now.timeIntervalSince(pulse.at)
      if age < 0.6 { breathe += 0.08 * (1 - age / 0.6) }
    }

    // Glow behind the mark.
    let haloRadius = radius * 1.35 * breathe
    let halo = Path(ellipseIn: CGRect(x: center.x - haloRadius, y: center.y - haloRadius, width: haloRadius * 2, height: haloRadius * 2))
    context.fill(halo, with: .radialGradient(
      Gradient(colors: [primary.opacity(0.28 * glow), primary.opacity(0)]),
      center: center, startRadius: 0, endRadius: haloRadius))

    // Rings: tilted ellipses around the core, turning with the state.
    let dash: [CGFloat]
    switch look.rings.style {
    case "dashed": dash = [line * 4, line * 3]
    case "dotted": dash = [line, line * 2.5]
    default: dash = []
    }
    for i in 0..<ringCount {
      let angle = Angle.radians(spin + Double(i) * .pi / Double(ringCount))
      var ring = context
      ring.translateBy(x: center.x, y: center.y)
      ring.rotate(by: angle)
      let w = radius * 0.92 * breathe
      let h = radius * 2 * breathe
      let rect = CGRect(x: -w / 2, y: -h / 2, width: w, height: h)
      let stroke = StrokeStyle(lineWidth: line, lineCap: .round, dash: state == .thinking && dash.isEmpty ? [line * 5, line * 3] : dash,
                               dashPhase: state == .thinking ? CGFloat(time * 40 * speed) : 0)
      ring.stroke(Path(ellipseIn: rect), with: .color(i.isMultiple(of: 2) ? primary : rim), style: stroke)
      if look.rings.style == "double" {
        ring.stroke(Path(ellipseIn: rect.insetBy(dx: line * 2, dy: line * 2)), with: .color(rim.opacity(0.6)), lineWidth: line * 0.6)
      }
    }

    // Listening: a level ring.
    if state == .listening {
      let r = radius * (1.1 + 0.35 * level)
      context.stroke(Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)),
                     with: .color(rim.opacity(0.5 + 0.5 * level)), lineWidth: line * 1.2)
    }

    // Working: one satellite per delegated run.
    if state == .working || !jobs.isEmpty && state != .error {
      let orbit = radius * 1.22
      for (index, job) in jobs.enumerated() {
        let a = time * 0.8 * speed + Double(index) * 2 * .pi / Double(max(jobs.count, 1))
        let p = CGPoint(x: center.x + orbit * CGFloat(cos(a)), y: center.y + orbit * CGFloat(sin(a)))
        let dot = max(3, side * 0.045)
        let tint: Color = job.state == "failed" ? Color(hex: 0xE5484D) : job.state == "done" ? Color(hex: 0x30A46C) : rim
        context.fill(Path(ellipseIn: CGRect(x: p.x - dot / 2, y: p.y - dot / 2, width: dot, height: dot)), with: .color(tint))
      }
    }

    // Core.
    let coreRadius = max(2, side * 0.05 * CGFloat(look.core.size) * breathe)
    context.fill(Path(ellipseIn: CGRect(x: center.x - coreRadius, y: center.y - coreRadius, width: coreRadius * 2, height: coreRadius * 2)),
                 with: .color(state == .error ? primary : rim))
  }
}
