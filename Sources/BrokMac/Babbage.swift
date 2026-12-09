import AppKit
import BrokKit
import SwiftUI

// Babbage, the main bot: the Brok Bot logo's character (assets/brok-bot-newspaper.svg, split by
// scripts/split_mascot.py into Mascot/*.svg), drawn as layers in one 1000-unit frame and moved
// by mood. The eyes are drawn here, not taken from the art, so they can blink and look around;
// the monocle's glass sits over the real right eye.

/// What Babbage is doing, the most pressing first in `of(status:browsing:)`.
enum BabbageMood: Equatable {
  /// Ready: looks here and there, bobs, blinks. After `BabbageAvatar.dozeAfter` of nothing it
  /// dozes off (`sleeping`) until something happens or the pointer comes over it.
  case awake
  /// A turn runs: it adjusts its monocle as it thinks.
  case working
  /// A turn is on the web: it reads the paper.
  case browsing
  /// An approval waits: it hops for attention.
  case needsYou
  case sleeping

  static func of(_ status: BrokStatus?, browsing: Bool = false) -> BabbageMood {
    switch status {
    case .working?, .replying?: return browsing ? .browsing : .working
    case .needsYou?: return .needsYou
    case .paused?: return .sleeping
    default: return .awake
    }
  }
}

/// The art's layers, rasterized once per size and kept: animation moves the bitmaps, so nothing
/// re-renders the vector art per frame.
@MainActor enum BabbageArt {
  enum Layer: String, CaseIterable { case head, mustache, monocle, hat, newspaper }
  private static var vectors: [Layer: NSImage] = [:]
  private static var bitmaps: [String: CGImage] = [:]

  static func image(_ layer: Layer, points: CGFloat) -> CGImage? {
    // Rounded up to 64 pixels at 2x, so a few sizes share one bitmap.
    let pixels = max(64, Int((points * 2 / 64).rounded(.up)) * 64)
    let key = "\(layer.rawValue)@\(pixels)"
    if let hit = bitmaps[key] { return hit }
    guard let vector = vector(layer) else { return nil }
    guard let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
    else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    vector.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
    NSGraphicsContext.restoreGraphicsState()
    let made = rep.cgImage
    if bitmaps.count > 48 { bitmaps.removeAll() }
    bitmaps[key] = made
    return made
  }
  private static func vector(_ layer: Layer) -> NSImage? {
    if let known = vectors[layer] { return known }
    guard let url = Bundle.assets.url(forResource: "babbage-\(layer.rawValue)", withExtension: "svg", subdirectory: "Mascot"),
      let image = NSImage(contentsOf: url) else { return nil }
    vectors[layer] = image
    return image
  }
}

/// One instant of Babbage, in the art's 1000-unit frame (y down). Every number is a blend of
/// what the mood does at this moment.
struct BabbagePose {
  var bodyY: Double = 0
  var tilt: Double = 0
  var gazeX: Double = 0
  var gazeY: Double = 0
  /// 1 is open; near 0 is closed.
  var leftEye: Double = 1
  var rightEye: Double = 1
  var monocleY: Double = 0
  var monocleTurn: Double = 0
  var hatY: Double = 0
  var hatTurn: Double = 0
  /// 0 is out of sight below; 1 is held up.
  var paper: Double = 0
  var paperTurn: Double = 0
  /// 0 to 1: how far into the doze (z's show while it is above 0.5).
  var sleep: Double = 0
  /// Where the round frame looks and how wide (`BabbageAvatar`).
  var cameraX: Double = 470
  var cameraY: Double = 425
  var span: Double = 640

  static func mix(_ a: BabbagePose, _ b: BabbagePose, _ t: Double) -> BabbagePose {
    func m(_ x: Double, _ y: Double) -> Double { x + (y - x) * t }
    return BabbagePose(
      bodyY: m(a.bodyY, b.bodyY), tilt: m(a.tilt, b.tilt), gazeX: m(a.gazeX, b.gazeX), gazeY: m(a.gazeY, b.gazeY),
      leftEye: m(a.leftEye, b.leftEye), rightEye: m(a.rightEye, b.rightEye), monocleY: m(a.monocleY, b.monocleY),
      monocleTurn: m(a.monocleTurn, b.monocleTurn), hatY: m(a.hatY, b.hatY), hatTurn: m(a.hatTurn, b.hatTurn),
      paper: m(a.paper, b.paper), paperTurn: m(a.paperTurn, b.paperTurn), sleep: m(a.sleep, b.sleep),
      cameraX: m(a.cameraX, b.cameraX), cameraY: m(a.cameraY, b.cameraY), span: m(a.span, b.span))
  }

  /// The pose for `mood` at `t` seconds; `still` is the resting frame (Reduce Motion, previews).
  static func of(_ mood: BabbageMood, at t: Double, seed: Double, still: Bool) -> BabbagePose {
    var pose = BabbagePose()
    let time = still ? 0 : t + seed
    func wave(_ period: Double, _ phase: Double = 0) -> Double { sin((time / period + phase) * 2 * .pi) }
    /// 1 down to near 0 and back over 0.14 s, every `period` seconds.
    func blink(_ period: Double, offset: Double = 0) -> Double {
      guard !still else { return 1 }
      let phase = (time + offset).truncatingRemainder(dividingBy: period)
      return phase < 0.14 ? 1 - sin(phase / 0.14 * .pi) * 0.92 : 1
    }
    switch mood {
    case .awake:
      pose.bodyY = wave(3.2) * 8
      // A new place to look every 2.6 s, eased into over 0.4 s.
      let spots: [(Double, Double)] = [(0, 0), (-16, -8), (15, -11), (11, 9), (-13, 7), (2, -14), (-6, 2)]
      let slot = Int(time / 2.6)
      let into = min(1, (time - Double(slot) * 2.6) / 0.4)
      let from = spots[(slot + spots.count - 1) % spots.count], to = spots[slot % spots.count]
      let eased = into * into * (3 - 2 * into)
      pose.gazeX = still ? 0 : from.0 + (to.0 - from.0) * eased
      pose.gazeY = still ? 0 : from.1 + (to.1 - from.1) * eased
      pose.tilt = pose.gazeX * 0.1
      let open = blink(3.7) * (Int(time / 3.7) % 4 == 3 ? blink(3.7, offset: -0.22) : 1)
      pose.leftEye = open
      pose.rightEye = open
      pose.hatTurn = wave(3.2, -0.15) * 1.2
    case .working:
      pose.bodyY = wave(1.6) * 4
      pose.gazeX = 6
      pose.gazeY = 4
      // Every 3 s it lifts the monocle, turns it a little to set it, and lets it fall back.
      let phase = still ? 0.8 : (time.truncatingRemainder(dividingBy: 3.0)) / 3.0
      if phase < 0.22 {
        let up = phase / 0.22
        pose.monocleY = -28 * up
        pose.monocleTurn = -11 * up
      } else if phase < 0.46 {
        pose.monocleY = -28
        pose.monocleTurn = -11 + 6 * sin((phase - 0.22) / 0.24 * 4 * .pi)
      } else if phase < 0.62 {
        let down = (phase - 0.46) / 0.16
        pose.monocleY = -28 * (1 - down) + sin(down * .pi) * 5
        pose.monocleTurn = -11 * (1 - down)
      }
      pose.rightEye = phase > 0.05 && phase < 0.55 ? 0.72 : blink(4.1)
      pose.leftEye = blink(4.1)
      pose.tilt = -1.5
    case .browsing:
      pose.paper = 1
      pose.bodyY = wave(2.8) * 4
      // Down at the paper, reading along the line and back.
      let line = (time / 3.4).truncatingRemainder(dividingBy: 1)
      pose.gazeX = still ? 0 : -14 + 28 * (line < 0.82 ? line / 0.82 : 1 - (line - 0.82) / 0.18)
      pose.gazeY = 16
      pose.tilt = 3
      pose.paperTurn = still ? 0 : (time.truncatingRemainder(dividingBy: 4.5) < 0.3 ? sin(time * 40) * 1.2 : 0)
      pose.leftEye = blink(4.4)
      pose.rightEye = pose.leftEye
      pose.cameraX = 560
      pose.cameraY = 560
      pose.span = 780
    case .needsYou:
      let hop = (time.truncatingRemainder(dividingBy: 1.8)) / 1.8
      pose.bodyY = still ? 0 : (hop < 0.24 ? -sin(hop / 0.24 * .pi) * 24 : 0)
      pose.gazeY = -6
      pose.leftEye = blink(2.9)
      pose.rightEye = pose.leftEye
      pose.hatY = still ? 0 : (hop < 0.24 ? -sin(hop / 0.24 * .pi) * 10 : 0)
    case .sleeping:
      pose.sleep = 1
      pose.bodyY = 10 + wave(4.2) * 5
      pose.tilt = 4
      pose.leftEye = 0.07
      pose.rightEye = 0.07
      pose.gazeY = 10
      pose.hatY = 18
      pose.hatTurn = 7
      pose.monocleY = 6
    }
    return pose
  }
}

/// Babbage in a round frame on the logo's dark ground: the main bot everywhere the app shows it.
/// `mood` comes from its state; on its own it dozes after `dozeAfter` of being awake, and the
/// pointer wakes it. It moves at 30 frames a second only while shown in the active app.
struct BabbageAvatar: View {
  var size: CGFloat
  var mood: BabbageMood = .awake
  /// Animates; false is the resting frame (tiny marks inline in text).
  var animated = true
  /// The soft glow behind it, where it greets (the welcome, onboarding).
  var glows = false
  static let dozeAfter: TimeInterval = 45
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.brokReducedEffects) private var previewReducedEffects
  @Environment(\.controlActiveState) private var activeState
  @Environment(\.palette) private var p
  @State private var shown = BabbageMood.awake
  @State private var from = BabbageMood.awake
  @State private var changedAt = Date.distantPast
  @State private var awakeSince = Date()
  @State private var seed = Double.random(in: 0..<20)
  private var still: Bool { !animated || systemReduceMotion || previewReducedEffects || RunMode.previewing }

  var body: some View {
    ZStack {
      if glows {
        // A ring of light just outside the frame; what is under the frame stays hidden by it.
        Circle().fill(RadialGradient(colors: [p.accent.opacity(0.32), p.accent.opacity(0)], center: .center,
                                     startRadius: size * 0.48, endRadius: size * 0.78))
          .frame(width: size * 1.56, height: size * 1.56)
          .allowsHitTesting(false)
      }
      Circle().fill(RadialGradient(
        colors: [Color(hex: 0x1E1E1E), Color(hex: 0x141414), Color(hex: 0x0D0D0D)], center: UnitPoint(x: 0.46, y: 0.38),
        startRadius: 0, endRadius: size * 0.68))
      TimelineView(.animation(minimumInterval: 1.0 / (current(Date()) == .sleeping ? 15 : 30), paused: still || activeState == .inactive)) { context in
        BabbageFigure(pose: pose(at: context.date), size: size)
      }
      .clipShape(Circle())
    }
    .frame(width: size, height: size)
    .onAppear { settle(mood) }
    .onChange(of: mood) { _, next in settle(next) }
    .onHover { inside in
      guard inside, mood == .awake else { return }
      wake()
    }
    .accessibilityHidden(true)
  }

  /// The mood showing at `date`: an awake Babbage dozes once `dozeAfter` has passed.
  private func current(_ date: Date) -> BabbageMood {
    if shown == .awake, !still, date.timeIntervalSince(awakeSince) > Self.dozeAfter { return .sleeping }
    return shown
  }
  private func pose(at date: Date) -> BabbagePose {
    let t = date.timeIntervalSinceReferenceDate
    let now = current(date)
    // A doze that began on its own blends in from the moment it began.
    let start: Date = now == .sleeping && shown == .awake ? awakeSince.addingTimeInterval(Self.dozeAfter) : changedAt
    let before: BabbageMood = now == .sleeping && shown == .awake ? .awake : from
    let target = BabbagePose.of(now, at: t, seed: seed, still: still)
    let progress = still ? 1 : min(1, max(0, date.timeIntervalSince(start) / 0.55))
    guard progress < 1, before != now else { return target }
    let eased = progress * progress * (3 - 2 * progress)
    return BabbagePose.mix(BabbagePose.of(before, at: t, seed: seed, still: still), target, eased)
  }
  private func settle(_ next: BabbageMood) {
    let now = Date()
    from = current(now)
    shown = next
    changedAt = now
    if next == .awake { awakeSince = now }
  }
  private func wake() {
    let now = Date()
    guard current(now) == .sleeping else {
      awakeSince = now
      return
    }
    from = .sleeping
    changedAt = now
    awakeSince = now
  }
}

/// The layers at one pose, framed by the pose's camera into a `size` circle.
struct BabbageFigure: View {
  let pose: BabbagePose
  let size: CGFloat

  var body: some View {
    // The canvas the art fills at the widest camera, so its bitmaps are never scaled up.
    let canvas: CGFloat = size * 1000 / 640
    let k: CGFloat = canvas / 1000
    let zoom: CGFloat = CGFloat(640 / pose.span)
    ZStack(alignment: .topLeading) {
      character(canvas: canvas, k: k)
    }
    .frame(width: canvas, height: canvas, alignment: .topLeading)
    .scaleEffect(zoom, anchor: UnitPoint(x: pose.cameraX / 1000, y: pose.cameraY / 1000))
    .offset(x: size / 2 - CGFloat(pose.cameraX) * k, y: size / 2 - CGFloat(pose.cameraY) * k)
    .frame(width: size, height: size, alignment: .topLeading)
  }

  @ViewBuilder private func character(canvas: CGFloat, k: CGFloat) -> some View {
    let headAnchor = UnitPoint(x: 0.46, y: 0.535)
    ZStack(alignment: .topLeading) {
      layer(.head, canvas)
      eyes(k)
      layer(.mustache, canvas).offset(x: CGFloat(pose.gazeX * 0.35) * k, y: CGFloat(pose.gazeY * 0.3) * k)
      layer(.monocle, canvas)
        .rotationEffect(.degrees(pose.monocleTurn), anchor: UnitPoint(x: 0.646, y: 0.467))
        .offset(x: CGFloat(pose.gazeX * 0.75) * k, y: CGFloat(pose.gazeY * 0.75 + pose.monocleY) * k)
      layer(.hat, canvas)
        .rotationEffect(.degrees(pose.hatTurn), anchor: UnitPoint(x: 0.42, y: 0.27))
        .offset(x: CGFloat(pose.gazeX * 0.2) * k, y: CGFloat(pose.hatY) * k)
    }
    .rotationEffect(.degrees(pose.tilt), anchor: headAnchor)
    .offset(y: CGFloat(pose.bodyY) * k)
    .overlay(alignment: .topLeading) {
      if pose.paper > 0.01 {
        layer(.newspaper, canvas)
          .rotationEffect(.degrees(pose.paperTurn), anchor: UnitPoint(x: 0.58, y: 0.74))
          .offset(y: CGFloat((1 - pose.paper) * 480 + pose.bodyY * 0.5) * k)
      }
    }
    .overlay(alignment: .topLeading) { if pose.sleep > 0.5 { snores(k).opacity((pose.sleep - 0.5) * 2) } }
  }

  @ViewBuilder private func layer(_ layer: BabbageArt.Layer, _ canvas: CGFloat) -> some View {
    if let image = BabbageArt.image(layer, points: canvas) {
      Image(decorative: image, scale: 2).resizable().interpolation(.high).frame(width: canvas, height: canvas)
    }
  }

  /// The two eyes as the art draws them (rounded bars turned 20 degrees), squashed for a blink.
  private func eyes(_ k: CGFloat) -> some View {
    let ink = LinearGradient(colors: [Color(hex: 0x070809), Color(hex: 0x1C1E22)], startPoint: .top, endPoint: .bottom)
    return ZStack(alignment: .topLeading) {
      eye(centre: CGPoint(x: 454, y: 469), width: 82, height: 186, open: pose.leftEye, k: k, ink: ink)
      eye(centre: CGPoint(x: 623, y: 415), width: 74, height: 180, open: pose.rightEye, k: k, ink: ink)
    }
  }
  private func eye(centre: CGPoint, width: CGFloat, height: CGFloat, open: Double, k: CGFloat, ink: LinearGradient) -> some View {
    let shown: CGFloat = max(width * 0.32, height * CGFloat(open))
    return Capsule().fill(ink)
      .frame(width: width * k, height: shown * k)
      .rotationEffect(.degrees(-20))
      .position(x: (centre.x + CGFloat(pose.gazeX)) * k, y: (centre.y + CGFloat(pose.gazeY)) * k)
  }

  /// Three z's drifting up and away from its hat while it dozes.
  private func snores(_ k: CGFloat) -> some View {
    let t = Date().timeIntervalSinceReferenceDate
    return ZStack(alignment: .topLeading) {
      ForEach(0..<3, id: \.self) { i in
        let phase = ((t / 3.0) + Double(i) / 3).truncatingRemainder(dividingBy: 1)
        Text("z").font(.system(size: (78 + CGFloat(i) * 16) * k, weight: .heavy, design: .rounded))
          .foregroundStyle(Color.white.opacity(0.95 * sin(phase * .pi)))
          .shadow(color: .black.opacity(0.5), radius: 6 * k)
          .position(x: (640 + CGFloat(phase) * 110) * k, y: (300 - CGFloat(phase) * 170) * k)
      }
    }
  }
}

/// Brok Bot's app icon (Icons/brok-app-icon.svg, the logo) in the macOS rounded-square plate.
@MainActor enum BrokDockIcon {
  /// The Dock icon of a run from a build folder, which has no icon file of its own.
  static func install() {
    guard let image = image(points: 512) else { return }
    NSApp.applicationIconImage = image
  }
  static func image(points: CGFloat) -> NSImage? {
    guard let url = Bundle.assets.url(forResource: "brok-app-icon", withExtension: "svg", subdirectory: "Icons"),
      let logo = NSImage(contentsOf: url) else { return nil }
    return NSImage(size: NSSize(width: points, height: points), flipped: false) { rect in
      // The macOS grid: the plate is 824 of 1024, with a 185-point corner.
      let inset = rect.width * 100 / 1024
      let plate = rect.insetBy(dx: inset, dy: inset)
      let radius = plate.width * 185 / 824
      NSGraphicsContext.saveGraphicsState()
      let shadow = NSShadow()
      shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
      shadow.shadowBlurRadius = rect.width * 0.02
      shadow.shadowOffset = NSSize(width: 0, height: -rect.width * 0.01)
      shadow.set()
      NSBezierPath(roundedRect: plate, xRadius: radius, yRadius: radius).fill()
      NSGraphicsContext.restoreGraphicsState()
      NSBezierPath(roundedRect: plate, xRadius: radius, yRadius: radius).addClip()
      logo.draw(in: plate)
      return true
    }
  }
}

#if DEBUG
/// `--render-babbage <folder>`: frames of every mood as PNGs, then quits. For checking the poses,
/// which UI previews draw still.
@MainActor enum BabbageRenders {
  static func run(into folder: String) {
    let moods: [(String, BabbageMood)] = [("awake", .awake), ("working", .working), ("browsing", .browsing),
                                           ("needsYou", .needsYou), ("sleeping", .sleeping)]
    try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    for (name, mood) in moods {
      for (index, t) in [0.0, 0.35, 0.9, 1.3, 2.0].enumerated() {
        let pose = BabbagePose.of(mood, at: t + 100, seed: 0, still: false)
        let view = ZStack {
          Circle().fill(Color(hex: 0x141414))
          BabbageFigure(pose: pose, size: 240).clipShape(Circle())
        }.frame(width: 240, height: 240)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let image = renderer.cgImage else { continue }
        let rep = NSBitmapImageRep(cgImage: image)
        let url = URL(fileURLWithPath: folder).appendingPathComponent("\(name)-\(index).png")
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
      }
    }
    print("rendered Babbage moods into \(folder)")
  }
}
#endif
