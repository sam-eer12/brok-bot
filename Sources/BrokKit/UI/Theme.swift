import BrokCore
import Foundation

/// Settings › General. System follows macOS and is the default.
public enum AppearancePreference: String, CaseIterable, Sendable {
  case system, light, dark
  public static let defaultsKey = "brok.appearance"
  /// Unknown or missing values fall back to System.
  public init(stored: String?) {
    self = stored.flatMap(AppearancePreference.init(rawValue:)) ?? .system
  }
  public var label: String {
    switch self {
    case .system: return "System"
    case .light: return "Light"
    case .dark: return "Dark"
    }
  }
  /// The palette to draw with, given whether macOS itself is currently dark.
  public func resolve(systemIsDark: Bool) -> AppearanceScheme {
    switch self {
    case .system: return systemIsDark ? .dark : .light
    case .light: return .light
    case .dark: return .dark
    }
  }
}

public typealias AppearanceScheme = BrokCore.AppearanceScheme

public extension AppearanceScheme {
  /// "Darken light webpages" only applies while the app itself is dark.
  func darkensPages(setting: Bool) -> Bool { self == .dark && setting }
  /// Whether a hologram is drawn as ink (for a light backdrop) or as light. In Brok's own
  /// windows the backdrop is Brok's palette. The ⌥Space hologram floats over other apps, which
  /// follow macOS: light on a white page showed almost nothing while Brok alone was dark.
  static func hologramInk(brokIsDark: Bool, macIsDark: Bool, overOtherApps: Bool) -> Bool {
    !(overOtherApps ? macIsDark : brokIsDark)
  }
}

/// A translucent token: a base color laid over whatever is beneath it.
public typealias ThemeWash = BrokCore.ThemeWash

/// One assistant tint: the key a profile stores (`AssistantColour.all`), the word the editor's
/// swatch reads, and its sRGB value in this palette.
public struct AssistantTint: Equatable, Sendable {
  public var key: String
  public var name: String
  public var rgb: UInt32
  public init(_ key: String, _ name: String, _ rgb: UInt32) {
    self.key = key
    self.name = name
    self.rgb = rgb
  }
}

/// The color tokens of one palette, as sRGB values. `Palette` in the app reads these, so the
/// contrast checks below always test the colors that are drawn.
public struct ThemeTokens: Equatable, Sendable {
  public var background, sidebar, card, panel, overlay, raised: UInt32
  public var ink, secondary, faint, accent, accentStrong: UInt32
  /// The keyboard's ring on a control that draws its own chrome (`keyboardFocusRing`), and the frame
  /// round a computer screen the person controls.
  public var focus: UInt32
  public var solid, onSolid, onAccent: UInt32
  public var success, danger, warning: UInt32
  public var privateBackground, privateAccent: UInt32
  public var line, borderStrong, hover, selected, scrim, bubble, track: ThemeWash
  /// The eight assistant tints, in the order new assistants take them. Only an assistant's petal
  /// and the editor's swatch use them; none is the warning amber, the danger red or the success
  /// green, so a petal never reads as a state. Indigo, the main assistant's, is a violet-blue
  /// apart from the blue `accent`.
  public var assistantTints: [AssistantTint]
  public func assistantTint(_ key: String?) -> UInt32 {
    assistantTints.first { $0.key == AssistantColour.key(key) }?.rgb ?? BotLook.colour(key)?.rgb ?? accent
  }

  init(from core: BrokThemeTokens) {
    self.background = core.background
    self.sidebar = core.sidebar
    self.card = core.card
    self.panel = core.panel
    self.overlay = core.overlay
    self.raised = core.raised
    self.ink = core.ink
    self.secondary = core.secondary
    self.faint = core.faint
    self.accent = core.accent
    self.accentStrong = core.accentStrong
    self.focus = core.focus
    self.solid = core.solid
    self.onSolid = core.onSolid
    self.onAccent = core.onAccent
    self.success = core.success
    self.danger = core.danger
    self.warning = core.warning
    self.privateBackground = core.privateBackground
    self.privateAccent = core.privateAccent
    self.line = core.line
    self.borderStrong = core.borderStrong
    self.hover = core.hover
    self.selected = core.selected
    self.scrim = core.scrim
    self.bubble = core.bubble
    self.track = core.track
    self.assistantTints = core.assistantTints.map { AssistantTint($0.key, $0.name, $0.rgb) }
  }

  /// Grok's dark set (Graphite), sourced from `BrokCore.BrokThemeTokens.dark`.
  public static let dark = ThemeTokens(from: .dark)

  /// Grok's light set (Paper), sourced from `BrokCore.BrokThemeTokens.light`.
  public static let light = ThemeTokens(from: .light)

  public static func tokens(_ scheme: AppearanceScheme) -> ThemeTokens {
    scheme == .dark ? .dark : .light
  }

  /// Text/background pairs that carry body or small text and must reach 4.5:1.
  /// `faint` on `raised` is excluded: only icons use it there.
  public var textPairs: [(name: String, foreground: UInt32, background: UInt32)] {
    var pairs: [(String, UInt32, UInt32)] = []
    let planes: [(String, UInt32)] = [
      ("background", background), ("sidebar", sidebar), ("card", card), ("panel", panel),
      ("overlay", overlay),
    ]
    let inks: [(String, UInt32)] = [
      ("ink", ink), ("secondary", secondary), ("faint", faint), ("accent", accent),
      ("success", success), ("danger", danger), ("warning", warning),
    ]
    for (inkName, inkValue) in inks {
      for (planeName, planeValue) in planes { pairs.append(("\(inkName)/\(planeName)", inkValue, planeValue)) }
    }
    pairs.append(("ink/raised", ink, raised))
    pairs.append(("secondary/raised", secondary, raised))
    for (planeName, planeValue) in [("background", background), ("sidebar", sidebar), ("card", card)] {
      pairs.append(("ink/selected·\(planeName)", ink, Contrast.composite(selected, over: planeValue)))
      pairs.append(("secondary/selected·\(planeName)", secondary, Contrast.composite(selected, over: planeValue)))
      pairs.append(("ink/hover·\(planeName)", ink, Contrast.composite(hover, over: planeValue)))
    }
    pairs.append(("ink/bubble·background", ink, Contrast.composite(bubble, over: background)))
    // The ⌥Space bar's reply card: your words in a bubble on the panel card.
    pairs.append(("ink/bubble·panel", ink, Contrast.composite(bubble, over: panel)))
    pairs.append(("ink/track·background", ink, Contrast.composite(track, over: background)))
    // The Working strip's chips and a task's pill: the detail in secondary on the track capsule.
    pairs.append(("secondary/track·background", secondary, Contrast.composite(track, over: background)))
    // Assistant petals on every plane they sit on, the sidebar's washes included.
    for tint in assistantTints {
      for (planeName, planeValue) in planes + [("raised", raised)] {
        pairs.append(("\(tint.key)/\(planeName)", tint.rgb, planeValue))
      }
      pairs.append(("\(tint.key)/hover·sidebar", tint.rgb, Contrast.composite(hover, over: sidebar)))
      pairs.append(("\(tint.key)/selected·sidebar", tint.rgb, Contrast.composite(selected, over: sidebar)))
    }
    pairs.append(("onSolid/solid", onSolid, solid))
    pairs.append(("privateAccent/privateBackground", privateAccent, privateBackground))
    pairs.append(("ink/privateBackground", ink, privateBackground))
    return pairs.map { (name: $0.0, foreground: $0.1, background: $0.2) }
  }

  /// Pairs that carry only icons, rings or large text and must reach 3:1: `faint` icons on
  /// `raised`, the focus ring on every plane, and the white glyph on an accent plate (send, a step's check).
  public var iconPairs: [(name: String, foreground: UInt32, background: UInt32)] {
    var pairs: [(String, UInt32, UInt32)] = [("faint/raised", faint, raised), ("onAccent/accent", onAccent, accent)]
    let planes: [(String, UInt32)] = [
      ("background", background), ("sidebar", sidebar), ("card", card), ("panel", panel),
      ("overlay", overlay), ("raised", raised),
    ]
    for (planeName, planeValue) in planes { pairs.append(("focus/\(planeName)", focus, planeValue)) }
    return pairs.map { (name: $0.0, foreground: $0.1, background: $0.2) }
  }
}

/// WCAG 2 relative luminance and contrast ratio for sRGB hex colors, delegated to `BrokCore.ThemeContrast`.
public enum Contrast {
  public static func luminance(_ rgb: UInt32) -> Double { ThemeContrast.relativeLuminance(rgb) }
  public static func ratio(_ a: UInt32, _ b: UInt32) -> Double { ThemeContrast.ratio(a, b) }
  /// The opaque color a wash produces over an opaque plane (straight sRGB alpha blending).
  public static func composite(_ wash: ThemeWash, over base: UInt32) -> UInt32 {
    ThemeContrast.composite(wash, over: base)
  }
}
