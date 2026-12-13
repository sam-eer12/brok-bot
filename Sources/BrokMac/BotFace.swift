import BrokKit
import SwiftUI

/// The bots' shapes (`BotLook.shapes`), each a path in a unit box: circles and soft polygons that
/// read at 18 points in the sidebar and at 120 in the Create new Bot sheet.
enum BotShapes {
  /// The shape filling `rect`. Overlapping parts are subpaths of one path, filled with the
  /// non-zero rule, so they read as one outline.
  static func path(_ shape: String, in rect: CGRect) -> Path {
    let unit = unitPath(shape)
    return unit.applying(CGAffineTransform(scaleX: rect.width, y: rect.height).concatenating(
      CGAffineTransform(translationX: rect.minX, y: rect.minY)))
  }

  /// Where the two eyes sit on the shape, as the middle of the pair in the unit box.
  static func eyes(_ shape: String) -> CGPoint {
    switch shape {
    case "triangle": return CGPoint(x: 0.5, y: 0.58)
    case "drop": return CGPoint(x: 0.6, y: 0.56)
    case "blob": return CGPoint(x: 0.52, y: 0.5)
    case "cloud": return CGPoint(x: 0.54, y: 0.52)
    case "sparkle": return CGPoint(x: 0.52, y: 0.5)
    default: return CGPoint(x: 0.54, y: 0.46)
    }
  }

  private static let cacheLock = NSLock()
  /// Guarded by `cacheLock`.
  nonisolated(unsafe) private static var cache: [String: Path] = [:]
  private static func unitPath(_ shape: String) -> Path {
    if let known = cacheLock.withLock({ cache[shape] }) { return known }
    let made = make(shape)
    cacheLock.withLock { cache[shape] = made }
    return made
  }

  private static func make(_ shape: String) -> Path {
    switch shape {
    case "cloud":
      return circles([(0.32, 0.58, 0.24), (0.52, 0.4, 0.27), (0.72, 0.58, 0.22), (0.5, 0.64, 0.26)])
    case "diamond":
      return roundedPolygon(regular(4, radius: 0.47, rotation: .pi / 4 + 0.26), corner: 0.12)
    case "sparkle":
      return polar(points: 4, base: 0.27, amplitude: 0.23, sharpness: 2.2, rotation: 0.3)
    case "clover":
      return circles([(0.33, 0.36, 0.22), (0.67, 0.36, 0.22), (0.33, 0.66, 0.22), (0.67, 0.66, 0.22), (0.5, 0.51, 0.22)])
    case "blob":
      // An organic lump: three overlapping circles, fuller at the top right.
      return circles([(0.44, 0.46, 0.32), (0.64, 0.6, 0.28), (0.34, 0.66, 0.22)])
    case "flower":
      var petals: [(CGFloat, CGFloat, CGFloat)] = []
      for i in 0..<6 {
        let a = CGFloat(i) * .pi / 3 + 0.2
        petals.append((0.5 + 0.24 * cos(a), 0.5 + 0.24 * sin(a), 0.19))
      }
      return circles(petals + [(0.5, 0.5, 0.26)])
    case "drop":
      // A teardrop in one outline: the tip, then round the circle the long way between the two
      // points where lines from the tip touch it (170.7 and -80.7 degrees from its centre).
      var path = Path()
      let centre = CGPoint(x: 0.56, y: 0.56), r: CGFloat = 0.38
      path.move(to: CGPoint(x: 0.12, y: 0.12))
      for step in 0...72 {
        let a = (170.7 - 251.4 * CGFloat(step) / 72) * .pi / 180
        path.addLine(to: CGPoint(x: centre.x + r * cos(a), y: centre.y + r * sin(a)))
      }
      path.closeSubpath()
      return path
    case "pill":
      let pill = Path(roundedRect: CGRect(x: 0.06, y: 0.24, width: 0.88, height: 0.52), cornerRadius: 0.26)
      return pill.applying(rotation(-0.2))
    case "triangle":
      return roundedPolygon([CGPoint(x: 0.1, y: 0.88), CGPoint(x: 0.3, y: 0.1), CGPoint(x: 0.94, y: 0.7)], corner: 0.12)
    case "pentagon":
      return roundedPolygon(regular(5, radius: 0.48, rotation: -.pi / 2 + 0.3), corner: 0.12)
    case "burst":
      return polar(points: 8, base: 0.38, amplitude: 0.09, sharpness: 1, rotation: 0.2)
    case "hexagon":
      return roundedPolygon(regular(6, radius: 0.48, rotation: 0.35), corner: 0.11)
    default:
      return Path(ellipseIn: CGRect(x: 0.04, y: 0.04, width: 0.92, height: 0.92))
    }
  }

  private static func circles(_ parts: [(CGFloat, CGFloat, CGFloat)]) -> Path {
    var path = Path()
    for (x, y, r) in parts { path.addEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)) }
    return path
  }
  private static func rotation(_ angle: CGFloat) -> CGAffineTransform {
    CGAffineTransform(translationX: 0.5, y: 0.5).rotated(by: angle).translatedBy(x: -0.5, y: -0.5)
  }
  private static func regular(_ sides: Int, radius: CGFloat, rotation: CGFloat) -> [CGPoint] {
    (0..<sides).map { i in
      let a = rotation + CGFloat(i) * 2 * .pi / CGFloat(sides)
      return CGPoint(x: 0.5 + radius * cos(a), y: 0.5 + radius * sin(a))
    }
  }
  /// A polygon whose corners are rounded by `corner` (in the unit box).
  private static func roundedPolygon(_ points: [CGPoint], corner: CGFloat) -> Path {
    var path = Path()
    let n = points.count
    for i in 0..<n {
      let previous = points[(i + n - 1) % n], here = points[i], next = points[(i + 1) % n]
      let into = unitVector(from: here, to: previous), out = unitVector(from: here, to: next)
      let start = CGPoint(x: here.x + into.x * corner, y: here.y + into.y * corner)
      let end = CGPoint(x: here.x + out.x * corner, y: here.y + out.y * corner)
      if i == 0 { path.move(to: start) } else { path.addLine(to: start) }
      path.addQuadCurve(to: end, control: here)
    }
    path.closeSubpath()
    return path
  }
  private static func unitVector(from a: CGPoint, to b: CGPoint) -> CGPoint {
    let dx = b.x - a.x, dy = b.y - a.y
    let length = max(0.0001, (dx * dx + dy * dy).squareRoot())
    return CGPoint(x: dx / length, y: dy / length)
  }
  /// A closed curve whose radius rises to `points` soft tips.
  private static func polar(points: Int, base: CGFloat, amplitude: CGFloat, sharpness: CGFloat, rotation: CGFloat) -> Path {
    var path = Path()
    let steps = 180
    for step in 0...steps {
      let a = CGFloat(step) / CGFloat(steps) * 2 * .pi
      let wave = pow(abs(cos(CGFloat(points) * (a + rotation) / 2)), sharpness)
      let r = base + amplitude * wave
      let point = CGPoint(x: 0.5 + r * cos(a), y: 0.5 + r * sin(a))
      if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
    }
    path.closeSubpath()
    return path
  }
}

/// A bot's face: its shape in its colour and two slanted eyes. It blinks every few seconds (its
/// own pace, from its id) and, while it works, bobs. The view only redraws for a blink: the
/// schedule is a list of dates, and SwiftUI animates the eyes between them. Still under Reduce
/// Motion and in previews.
struct BotFaceView: View {
  let shape: String
  let colour: Color
  var size: CGFloat
  /// Seeds the blink pace, so faces on screen together do not blink in step.
  var seed: String = ""
  var working = false
  /// Eyes closed (a new bot before its name has a letter).
  var closedEyes = false
  var animated = true
  @Environment(\.palette) private var p
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.brokReducedEffects) private var previewReducedEffects
  @State private var start = Date()
  @State private var lifted = false
  private var moves: Bool { animated && !systemReduceMotion && !previewReducedEffects && !RunMode.previewing }
  private var period: TimeInterval {
    let code = seed.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
    return 3.4 + Double(code % 17) / 10
  }

  var body: some View {
    Group {
      if moves {
        TimelineView(.explicit(blinkDates)) { context in
          face(blinking: isBlinking(at: context.date))
        }
      } else {
        face(blinking: false)
      }
    }
    .frame(width: size, height: size)
    .offset(y: working && moves && lifted ? -size * 0.05 : 0)
    .animation(working && moves ? .easeInOut(duration: 0.6).repeatForever(autoreverses: true) : .default, value: lifted)
    .onAppear { lifted = working }
    .onChange(of: working) { _, now in lifted = now }
    .accessibilityHidden(true)
  }

  /// The next minute of blink starts and ends.
  private var blinkDates: [Date] {
    (0..<Int(60 / period)).flatMap { i -> [Date] in
      let at = start.addingTimeInterval(period * Double(i + 1))
      return [at, at.addingTimeInterval(0.13)]
    }
  }
  private func isBlinking(at date: Date) -> Bool {
    let phase = date.timeIntervalSince(start).truncatingRemainder(dividingBy: period)
    return phase < 0.1 && date.timeIntervalSince(start) >= period
  }

  private func face(blinking: Bool) -> some View {
    let eyes = BotShapes.eyes(shape)
    let eyeInk: Color = colour.isLight ? Color(hex: 0x1E1E1E) : Color(hex: 0x141414).opacity(0.92)
    let closed = closedEyes || blinking
    return ZStack(alignment: .topLeading) {
      BotShapes.path(shape, in: CGRect(x: 0, y: 0, width: size, height: size)).fill(colour)
      if !p.isDark {
        BotShapes.path(shape, in: CGRect(x: 0, y: 0, width: size, height: size))
          .stroke(Color.black.opacity(0.08), lineWidth: max(0.5, size / 80))
      }
      ForEach(0..<2, id: \.self) { side in
        let x = eyes.x + (side == 0 ? -0.085 : 0.085)
        let y = eyes.y + (side == 0 ? 0.015 : -0.015)
        Capsule().fill(eyeInk)
          .frame(width: size * 0.088, height: size * 0.2 * (closed ? 0.18 : 1))
          .rotationEffect(.degrees(-22))
          .position(x: size * x, y: size * y)
          .animation(.easeInOut(duration: 0.07), value: closed)
      }
    }
    .frame(width: size, height: size)
  }
}

extension Color {
  /// True for the pale colours (white, yellow), which take darker eyes and an outline on light planes.
  var isLight: Bool {
    let ns = NSColor(self).usingColorSpace(.sRGB) ?? .gray
    return 0.299 * ns.redComponent + 0.587 * ns.greenComponent + 0.114 * ns.blueComponent > 0.75
  }
}

/// The shape and colour a bot wears, read from the roster: the face for `owner` everywhere an
/// assistant mark is drawn without its profile at hand.
@MainActor enum BotLookup {
  static func shape(_ owner: String) -> String {
    let stored = RelayOrchestrator.shared?.team.profiles.first { $0.id == owner }?.shape
    return BotLook.shape(stored: stored, id: owner)
  }
}
