import AppKit
import SwiftUI

/// The sidebar header's art. Brok draws no video in its chrome (docs/ASSET_SPEC.md §2.5): when
/// the brand pack ships `Wallpapers/sidebar-accent-{dark,light}@2x.png` the card shows that plate,
/// otherwise the daily drawing (`SidebarHeaderArt`).
struct SidebarHeaderMedia: View {
  @Environment(\.palette) private var p
  /// The card never shows a dark film now, so what is drawn on it follows the palette.
  static func showsFilm(reducedEffects: Bool) -> Bool { false }
  var body: some View {
    if let plate = BrokPlate.image(p.isDark ? "sidebar-accent-dark@2x" : "sidebar-accent-light@2x") {
      Image(nsImage: plate).resizable().aspectRatio(contentMode: .fill)
    } else {
      SidebarHeaderArt()
    }
  }
}

/// Optional brand plates (PNG) from the resource bundle's Wallpapers folder. Missing plates are
/// not an error: every caller has a drawn fallback until the Brok Bot logo pack lands.
enum BrokPlate {
  @MainActor private static var cache: [String: NSImage?] = [:]
  @MainActor static func image(_ name: String) -> NSImage? {
    if let hit = cache[name] { return hit }
    let found = Bundle.assets.url(forResource: name, withExtension: "png", subdirectory: "Wallpapers")
      .flatMap(NSImage.init(contentsOf:))
    cache[name] = found
    return found
  }
}
