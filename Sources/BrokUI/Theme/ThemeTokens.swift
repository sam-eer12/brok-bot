import BrokCore
import Foundation
import SwiftUI

public enum AppearancePreference: String, Codable, CaseIterable, Sendable, Identifiable {
  case system
  case dark
  case light

  public var id: String { rawValue }

  public var label: String {
    switch self {
    case .system: return "System"
    case .dark: return "Dark"
    case .light: return "Light"
    }
  }
}

public enum AssistantTint: String, Codable, CaseIterable, Sendable, Identifiable {
  case sky, teal, violet, rose, tangerine, moss, slate, indigo

  public var id: String { rawValue }

  public var color: Color {
    let rgb = BrokThemeTokens.dark.assistantTint(rawValue)
    return Color(hex: rgb)
  }
}

/// Serein's Graphite (dark) & Paper (light) palette mapped directly from `BrokThemeTokens`
/// for Brok Bot.
public struct ThemePalette: Sendable {
  public let tokens: BrokThemeTokens
  public let isDark: Bool

  public init(tokens: BrokThemeTokens, isDark: Bool) {
    self.tokens = tokens
    self.isDark = isDark
  }

  public static let dark = ThemePalette(tokens: .dark, isDark: true)
  public static let light = ThemePalette(tokens: .light, isDark: false)

  public var background: Color { Color(hex: tokens.background) }
  public var canvas: Color { background }
  public var sidebar: Color { Color(hex: tokens.sidebar) }
  public var card: Color { Color(hex: tokens.panel) }
  public var panel: Color { Color(hex: tokens.panel) }
  public var overlay: Color { Color(hex: tokens.overlay) }
  public var raised: Color { Color(hex: tokens.raised) }
  public var elevatedCard: Color { raised }
  public var ink: Color { Color(hex: tokens.ink) }
  public var inkPrimary: Color { ink }
  public var secondary: Color { Color(hex: tokens.secondary) }
  public var inkSecondary: Color { secondary }
  public var faint: Color { Color(hex: tokens.faint) }
  public var accent: Color { Color(hex: tokens.accent) }
  public var accentStrong: Color { Color(hex: tokens.accentStrong) }
  public var solid: Color { Color(hex: tokens.solid) }
  public var onSolid: Color { Color(hex: tokens.onSolid) }
  public var onAccent: Color { Color(hex: tokens.onAccent) }
  public var success: Color { Color(hex: tokens.success) }
  public var warning: Color { Color(hex: tokens.warning) }
  public var danger: Color { Color(hex: tokens.danger) }
  public var border: Color { Color(wash: tokens.line) }
  public var line: Color { border }
  public var hairline: Color { isDark ? Color(hex: 0xF5F5F5).opacity(0.059) : Color(hex: 0x1C1C1C).opacity(0.078) }
  public var borderStrong: Color { Color(wash: tokens.borderStrong) }
  public var hover: Color { Color(wash: tokens.hover) }
  public var selected: Color { Color(wash: tokens.selected) }
  public var bubble: Color { Color(wash: tokens.bubble) }
  public var track: Color { Color(wash: tokens.track) }
  public var pill: Color { isDark ? overlay : track }
  public var userBubble: Color { isDark ? Color(hex: 0xF5F5F5).opacity(0.18) : Color(hex: 0x1C1C1C) }
  public var onUserBubble: Color { .white }
  public var assistantBubble: Color { bubble }
  public var edge: Color { isDark ? Color(hex: 0xF5F5F5).opacity(0.10) : Color(hex: 0x1C1C1C).opacity(0.122) }

  public static func resolve(_ preference: AppearancePreference, systemScheme: ColorScheme) -> ThemePalette {
    switch preference {
    case .dark: return .dark
    case .light: return .light
    case .system: return systemScheme == .dark ? .dark : .light
    }
  }
}

/// Serein's exact spacing, corner radii, and type scale shared across Brok Bot screens.
public enum UIStyle {
  public static let chromeInset: CGFloat = 8
  public static let contentRadius: CGFloat = 10
  public static let panelRadius: CGFloat = 10
  public static let controlRadius: CGFloat = 6
  public static let rowRadius: CGFloat = 8
  public static let bubbleRadius: CGFloat = 16
  public static let composerWidth: CGFloat = 768
  public static let composerRadius: CGFloat = 26
  public static let listWidth: CGFloat = 768
  public static let cardsWidth: CGFloat = 960
  public static let sidebarUsual: CGFloat = 244
  public static let sidebarRailWidth: CGFloat = 62
  public static let sidebarRowHeight: CGFloat = 30
  public static let headerHeight: CGFloat = 44

  public static func font(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
    .system(size: size, weight: weight)
  }

  public static func mono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
    .system(size: size, weight: weight, design: .monospaced)
  }
}

public extension Color {
  init(hex: UInt32, opacity: Double = 1.0) {
    let r = Double((hex >> 16) & 0xFF) / 255.0
    let g = Double((hex >> 8) & 0xFF) / 255.0
    let b = Double(hex & 0xFF) / 255.0
    self.init(.sRGB, red: r, green: g, blue: b, opacity: opacity)
  }

  init(wash: ThemeWash) {
    self.init(hex: wash.rgb, opacity: wash.opacity)
  }
}

/// Wraps generated HTML artifacts with a strict no-network Content-Security-Policy
/// for isolated rendering in `WKWebView`.
public enum SandboxedArtifactHTML {
  public static let cspDirective = "default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:;"

  public static func wrap(bodyHTML: String, isDark: Bool = true) -> String {
    let bg = isDark ? "#121212" : "#FCFCFC"
    let fg = isDark ? "#F5F5F5" : "#1C1C1C"
    return """
    <!doctype html>
    <html>
    <head>
      <meta charset="utf-8" />
      <meta http-equiv="Content-Security-Policy" content="\(cspDirective)" />
      <style>
        html, body {
          margin: 0;
          padding: 16px;
          background: \(bg);
          color: \(fg);
          font-family: -apple-system, BlinkMacSystemFont, sans-serif;
          line-height: 1.5;
        }
        pre, code { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; }
      </style>
    </head>
    <body>
    \(bodyHTML)
    </body>
    </html>
    """
  }
}

/// Loads bundled trusted skills & `PageKit.js` from `BrokUI`'s SwiftPM resource bundle.
public enum BrokBundledResources {
  public static func pageKitScript() -> String? {
    guard let url = Bundle.module.url(forResource: "PageKit", withExtension: "js", subdirectory: "Resources") else {
      return nil
    }
    return try? String(contentsOf: url, encoding: .utf8)
  }

  public static func loadBundledSkills() -> [TrustedSkill] {
    guard let urls = Bundle.module.urls(forResourcesWithExtension: "md", subdirectory: "Resources/Skills") else {
      return []
    }
    return urls.sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap { url in
      guard let content = try? String(contentsOf: url, encoding: .utf8) else { return nil }
      let slug = url.deletingPathExtension().lastPathComponent
      return TrustedSkill.parse(slug: slug, markdown: content)
    }
  }
}
