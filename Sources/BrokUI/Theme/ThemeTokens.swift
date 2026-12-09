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
  case sky, teal, violet, emerald, coral, gold, rose, slate

  public var id: String { rawValue }

  public var color: Color {
    switch self {
    case .sky: return Color(hex: 0x38BDF8)
    case .teal: return Color(hex: 0x2DD4BF)
    case .violet: return Color(hex: 0xA78BFA)
    case .emerald: return Color(hex: 0x34D399)
    case .coral: return Color(hex: 0xFB7185)
    case .gold: return Color(hex: 0xFBBF24)
    case .rose: return Color(hex: 0xF472B6)
    case .slate: return Color(hex: 0x94A3B8)
    }
  }
}

public struct ThemePalette: Sendable {
  public let isDark: Bool
  public let canvas: Color
  public let sidebar: Color
  public let card: Color
  public let elevatedCard: Color
  public let border: Color
  public let inkPrimary: Color
  public let inkSecondary: Color
  public let accent: Color
  public let success: Color
  public let warning: Color
  public let danger: Color

  public static let dark = ThemePalette(
    isDark: true,
    canvas: Color(hex: 0x121212),
    sidebar: Color(hex: 0x0E0E0E),
    card: Color(hex: 0x1A1A1A),
    elevatedCard: Color(hex: 0x222222),
    border: Color(hex: 0x2A2A2A),
    inkPrimary: Color(hex: 0xF5F5F5),
    inkSecondary: Color(hex: 0xA0A0A0),
    accent: Color(hex: 0x38BDF8),
    success: Color(hex: 0x34D399),
    warning: Color(hex: 0xFBBF24),
    danger: Color(hex: 0xF87171)
  )

  public static let light = ThemePalette(
    isDark: false,
    canvas: Color(hex: 0xFAF9F7),
    sidebar: Color(hex: 0xF2F0EC),
    card: Color(hex: 0xFFFFFF),
    elevatedCard: Color(hex: 0xF7F5F0),
    border: Color(hex: 0xE4E1DA),
    inkPrimary: Color(hex: 0x141414),
    inkSecondary: Color(hex: 0x5C5A55),
    accent: Color(hex: 0x0284C7),
    success: Color(hex: 0x059669),
    warning: Color(hex: 0xD97706),
    danger: Color(hex: 0xDC2626)
  )

  public static func resolve(_ preference: AppearancePreference, systemScheme: ColorScheme) -> ThemePalette {
    switch preference {
    case .dark: return .dark
    case .light: return .light
    case .system: return systemScheme == .dark ? .dark : .light
    }
  }
}

public extension Color {
  init(hex: UInt32, opacity: Double = 1.0) {
    let r = Double((hex >> 16) & 0xFF) / 255.0
    let g = Double((hex >> 8) & 0xFF) / 255.0
    let b = Double(hex & 0xFF) / 255.0
    self.init(.sRGB, red: r, green: g, blue: b, opacity: opacity)
  }
}

/// Wraps generated HTML artifacts with a strict no-network Content-Security-Policy
/// for isolated rendering in `WKWebView`.
public enum SandboxedArtifactHTML {
  public static let cspDirective = "default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:;"

  public static func wrap(bodyHTML: String, isDark: Bool = true) -> String {
    let bg = isDark ? "#121212" : "#FAF9F7"
    let fg = isDark ? "#F5F5F5" : "#141414"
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
