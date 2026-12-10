import Foundation

public enum AppearanceScheme: String, Codable, Sendable, Equatable {
  case dark
  case light
}

public struct ThemeWash: Equatable, Sendable {
  public var rgb: UInt32
  public var alpha: Double

  public var opacity: Double {
    get { alpha }
    set { alpha = newValue }
  }

  public init(_ rgb: UInt32, _ alpha: Double) {
    self.rgb = rgb
    self.alpha = alpha
  }
}

public struct BrokTintSpec: Equatable, Sendable, Identifiable {
  public var id: String { key }
  public var key: String
  public var name: String
  public var rgb: UInt32

  public init(_ key: String, _ name: String, _ rgb: UInt32) {
    self.key = key
    self.name = name
    self.rgb = rgb
  }
}

/// WCAG 2.1 sRGB contrast math verifying Serein-derived Dark (Graphite) & Light (Paper) planes.
public enum ThemeContrast {
  public static func relativeLuminance(_ rgb: UInt32) -> Double {
    func channel(_ shift: Int) -> Double {
      let c = Double((rgb >> shift) & 0xFF) / 255.0
      return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
  }

  public static func composite(_ wash: ThemeWash, over base: UInt32) -> UInt32 {
    func mix(_ shift: Int) -> UInt32 {
      let fg = Double((wash.rgb >> shift) & 0xFF)
      let bg = Double((base >> shift) & 0xFF)
      let blended = Int((fg * wash.opacity + bg * (1.0 - wash.opacity)).rounded())
      return UInt32(max(0, min(255, blended))) << shift
    }
    return mix(16) | mix(8) | mix(0)
  }

  public static func ratio(_ foreground: UInt32, _ background: UInt32) -> Double {
    let l1 = relativeLuminance(foreground)
    let l2 = relativeLuminance(background)
    let lighter = max(l1, l2)
    let darker = min(l1, l2)
    return (lighter + 0.05) / (darker + 0.05)
  }
}

/// Exact Grok-inspired Graphite (dark) & Paper (light) tokens ported from Serein for Brok Bot.
public struct BrokThemeTokens: Equatable, Sendable {
  public var background, sidebar, card, panel, overlay, raised: UInt32
  public var ink, secondary, faint, accent, accentStrong: UInt32
  public var focus, solid, onSolid, onAccent: UInt32
  public var success, danger, warning: UInt32
  public var privateBackground, privateAccent: UInt32
  public var line, borderStrong, hover, selected, scrim, bubble, track: ThemeWash
  public var assistantTints: [BrokTintSpec]

  public func assistantTint(_ key: String?) -> UInt32 {
    assistantTints.first { $0.key == key }?.rgb ?? accent
  }

  public static let dark = BrokThemeTokens(
    background: 0x121212, sidebar: 0x0E0E0E, card: 0x121212, panel: 0x161616, overlay: 0x1F1F1F,
    raised: 0x1F1F1F,
    ink: 0xF5F5F5, secondary: 0xA8A8A8, faint: 0x8D8D8D, accent: 0x1E87F6, accentStrong: 0x126FD4,
    focus: 0x1884FC,
    solid: 0xF5F5F5, onSolid: 0x121212, onAccent: 0xFFFFFF,
    success: 0x00BA69, danger: 0xFF6463, warning: 0xE28600,
    privateBackground: 0x0B090F, privateAccent: 0xB79CFF,
    line: ThemeWash(0xF5F5F5, 0.102), borderStrong: ThemeWash(0xF5F5F5, 0.22),
    hover: ThemeWash(0xF5F5F5, 0.059), selected: ThemeWash(0xF5F5F5, 0.078),
    scrim: ThemeWash(0x000000, 0.70), bubble: ThemeWash(0xF5F5F5, 0.059),
    track: ThemeWash(0xF5F5F5, 0.059),
    assistantTints: [
      BrokTintSpec("sky", "Sky", 0x5EB1FF), BrokTintSpec("teal", "Teal", 0x3CC7C0),
      BrokTintSpec("violet", "Violet", 0xB48CFF), BrokTintSpec("rose", "Rose", 0xFF7EB3),
      BrokTintSpec("tangerine", "Tangerine", 0xFF9A5C), BrokTintSpec("moss", "Moss", 0xA3C76A),
      BrokTintSpec("slate", "Slate", 0xA8B3C7), BrokTintSpec("indigo", "Indigo", 0x7C86FF),
    ]
  )

  public static let light = BrokThemeTokens(
    background: 0xFCFCFC, sidebar: 0xF5F5F5, card: 0xFCFCFC, panel: 0xFFFFFF, overlay: 0xFFFFFF,
    raised: 0xFFFFFF,
    ink: 0x1C1C1C, secondary: 0x646464, faint: 0x707070, accent: 0x126FD4, accentStrong: 0x126FD4,
    focus: 0x1E86FC,
    solid: 0x1C1C1C, onSolid: 0xFCFCFC, onAccent: 0xFFFFFF,
    success: 0x008048, danger: 0xCD2834, warning: 0xA35F00,
    privateBackground: 0xF5F1FC, privateAccent: 0x6A3FCB,
    line: ThemeWash(0x1C1C1C, 0.122), borderStrong: ThemeWash(0x1C1C1C, 0.239),
    hover: ThemeWash(0x1C1C1C, 0.059), selected: ThemeWash(0x1C1C1C, 0.078),
    scrim: ThemeWash(0x000000, 0.50), bubble: ThemeWash(0x1C1C1C, 0.059),
    track: ThemeWash(0x1C1C1C, 0.059),
    assistantTints: [
      BrokTintSpec("sky", "Sky", 0x0A5CA8), BrokTintSpec("teal", "Teal", 0x0D6B64),
      BrokTintSpec("violet", "Violet", 0x7136D6), BrokTintSpec("rose", "Rose", 0xB3165A),
      BrokTintSpec("tangerine", "Tangerine", 0xA3410D), BrokTintSpec("moss", "Moss", 0x4A661D),
      BrokTintSpec("slate", "Slate", 0x4B5568), BrokTintSpec("indigo", "Indigo", 0x4F46E5),
    ]
  )

  public static func tokens(_ scheme: AppearanceScheme) -> BrokThemeTokens {
    scheme == .dark ? .dark : .light
  }

  public var textPairs: [(name: String, foreground: UInt32, background: UInt32)] {
    var pairs: [(String, UInt32, UInt32)] = []
    let planes: [(String, UInt32)] = [
      ("background", background), ("sidebar", sidebar), ("card", card), ("panel", panel), ("overlay", overlay),
    ]
    let inks: [(String, UInt32)] = [
      ("ink", ink), ("secondary", secondary), ("faint", faint), ("accent", accent),
      ("success", success), ("danger", danger), ("warning", warning),
    ]
    for (inkName, inkVal) in inks {
      for (planeName, planeVal) in planes {
        pairs.append(("\(inkName)/\(planeName)", inkVal, planeVal))
      }
    }
    pairs.append(("ink/raised", ink, raised))
    pairs.append(("secondary/raised", secondary, raised))
    for (planeName, planeVal) in [("background", background), ("sidebar", sidebar), ("card", card)] {
      pairs.append(("ink/selected·\(planeName)", ink, ThemeContrast.composite(selected, over: planeVal)))
      pairs.append(("secondary/selected·\(planeName)", secondary, ThemeContrast.composite(selected, over: planeVal)))
      pairs.append(("ink/hover·\(planeName)", ink, ThemeContrast.composite(hover, over: planeVal)))
    }
    pairs.append(("ink/bubble·background", ink, ThemeContrast.composite(bubble, over: background)))
    return pairs
  }
}
