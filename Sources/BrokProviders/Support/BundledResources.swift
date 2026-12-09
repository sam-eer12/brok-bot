import BrokCore
import Foundation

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

/// Loads bundled trusted skills & `PageKit.js` from `BrokProviders`' SwiftPM resource bundle.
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
