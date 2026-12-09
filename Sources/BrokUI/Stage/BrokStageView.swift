import SwiftUI

public enum BrokVisualState: Equatable, Sendable {
  case idle
  case listening(level: Double)
  case thinking
  case working(activeJobs: Int)
  case speaking(level: Double)
  case needsYou
  case error
}

/// Native SwiftUI Canvas state visualizer replacing Serein's WebGL Three.js WKWebView and MP4 loops.
/// Consumes 0% CPU/GPU when `isActive == false` or when macOS Reduce Motion is enabled.
public struct BrokStageView: View {
  public var state: BrokVisualState
  public var tint: AssistantTint
  public var size: CGFloat
  public var isActive: Bool

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  public init(
    state: BrokVisualState,
    tint: AssistantTint = .sky,
    size: CGFloat = 38,
    isActive: Bool = true
  ) {
    self.state = state
    self.tint = tint
    self.size = size
    self.isActive = isActive
  }

  private var shouldAnimate: Bool {
    guard isActive, !reduceMotion else { return false }
    switch state {
    case .error:
      return false
    case .idle, .listening, .thinking, .working, .speaking, .needsYou:
      return true
    }
  }

  public var body: some View {
    Group {
      if shouldAnimate {
        TimelineView(.animation(minimumInterval: state == .idle ? 1.0 / 15.0 : 1.0 / 30.0)) { timeline in
          stageCanvas(phase: timeline.date.timeIntervalSinceReferenceDate)
        }
      } else {
        stageCanvas(phase: 0)
      }
    }
    .frame(width: size, height: size)
    .accessibilityLabel(accessibilityText)
  }

  private var accessibilityText: String {
    switch state {
    case .idle: return "Brok idle"
    case .listening: return "Brok listening"
    case .thinking: return "Brok thinking"
    case .working(let jobs): return "Brok working on \(jobs) active job\(jobs == 1 ? "" : "s")"
    case .speaking: return "Brok speaking"
    case .needsYou: return "Brok needs your approval"
    case .error: return "Brok encountered an error"
    }
  }

  private var stateAccentColor: Color {
    switch state {
    case .needsYou: return ThemePalette.dark.warning
    case .error: return ThemePalette.dark.danger
    case .idle, .listening, .thinking, .working, .speaking: return tint.color
    }
  }

  @ViewBuilder
  private func stageCanvas(phase: TimeInterval) -> some View {
    let accent = stateAccentColor
    Canvas { context, canvasSize in
      let center = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
      let radius = min(canvasSize.width, canvasSize.height) * 0.42

      // Outer ring / reactive waveform
      switch state {
      case .idle:
        let pulse = reduceMotion ? 0.25 : 0.20 + 0.10 * sin(phase * 1.4)
        let ringRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        context.stroke(Path(ellipseIn: ringRect), with: .color(accent.opacity(pulse)), lineWidth: 1.5)

      case .listening(let level), .speaking(let level):
        let amp = max(0.05, min(1.0, level))
        let r = radius * (0.92 + 0.14 * amp * (reduceMotion ? 1.0 : (0.7 + 0.3 * sin(phase * 8.0))))
        let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
        context.stroke(Path(ellipseIn: rect), with: .color(accent.opacity(0.85)), lineWidth: 2.2)

      case .thinking:
        let startDeg = reduceMotion ? 0.0 : (phase * 140).truncatingRemainder(dividingBy: 360)
        var arc = Path()
        arc.addArc(
          center: center,
          radius: radius,
          startAngle: .degrees(startDeg),
          endAngle: .degrees(startDeg + 230),
          clockwise: false
        )
        context.stroke(arc, with: .color(accent), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))

      case .working(let activeJobs):
        let ringRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        context.stroke(Path(ellipseIn: ringRect), with: .color(accent.opacity(0.35)), lineWidth: 1.5)
        let satellites = max(1, min(3, activeJobs))
        for idx in 0..<satellites {
          let angle = (reduceMotion ? 0 : phase * 2.2) + Double(idx) * (2.0 * .pi / Double(satellites))
          let sx = center.x + CGFloat(cos(angle)) * radius
          let sy = center.y + CGFloat(sin(angle)) * radius
          let dot = CGRect(x: sx - 2.5, y: sy - 2.5, width: 5, height: 5)
          context.fill(Path(ellipseIn: dot), with: .color(accent))
        }

      case .needsYou:
        let alpha = reduceMotion ? 0.9 : 0.55 + 0.35 * sin(phase * 4.0)
        let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        context.stroke(Path(ellipseIn: rect), with: .color(accent.opacity(alpha)), lineWidth: 2.5)

      case .error:
        let rect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        context.stroke(Path(ellipseIn: rect), with: .color(accent), lineWidth: 2.2)
      }

      // Geometric Brok Bot core emblem (hex-rounded badge + twin eyes)
      let coreRadius = radius * 0.54
      let coreRect = CGRect(
        x: center.x - coreRadius,
        y: center.y - coreRadius,
        width: coreRadius * 2,
        height: coreRadius * 2
      )
      let corePath = Path(roundedRect: coreRect, cornerRadius: coreRadius * 0.42)
      context.fill(corePath, with: .color(accent.opacity(0.18)))
      context.stroke(corePath, with: .color(accent), lineWidth: 1.6)

      let eyeOffset = coreRadius * 0.34
      let eyeRadius = max(1.3, coreRadius * 0.14)
      let leftEye = CGRect(x: center.x - eyeOffset - eyeRadius, y: center.y - eyeRadius, width: eyeRadius * 2, height: eyeRadius * 2)
      let rightEye = CGRect(x: center.x + eyeOffset - eyeRadius, y: center.y - eyeRadius, width: eyeRadius * 2, height: eyeRadius * 2)
      context.fill(Path(ellipseIn: leftEye), with: .color(accent))
      context.fill(Path(ellipseIn: rightEye), with: .color(accent))
    }
  }
}
