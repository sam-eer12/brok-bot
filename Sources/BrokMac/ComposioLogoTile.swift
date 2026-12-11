import AppKit
import BrokKit
import SwiftUI

// MARK: - Remote Composio logo cache & tile

private final class HTTPSOnlyRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  func urlSession(
    _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
  ) {
    guard let url = request.url, ComposioLogoCache.isSafeLogoURL(url) else {
      completionHandler(nil)
      return
    }
    completionHandler(request)
  }
}

/// In-memory cache for Composio toolkit logos (`meta.logo`), using `NSImage(data:)` so both
/// raster images (PNG/WebP/JPEG) and vector SVGs render crisply on macOS without flickering.
@MainActor final class ComposioLogoCache {
  static let shared = ComposioLogoCache()
  private static let maxBytes = 512 * 1024
  private static let session = URLSession(
    configuration: EphemeralHTTP.configuration(resourceTimeout: 15),
    delegate: HTTPSOnlyRedirects(),
    delegateQueue: nil
  )

  private let cache: NSCache<NSString, NSImage> = {
    let c = NSCache<NSString, NSImage>()
    c.countLimit = 400
    return c
  }()
  private var inFlight: [String: Task<NSImage?, Never>] = [:]
  private var failed: Set<String> = []

  nonisolated static func isSafeLogoURL(_ url: URL) -> Bool {
    guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(), !host.isEmpty else { return false }
    if host == "localhost" || host == "127.0.0.1" || host == "::1" || host == "0.0.0.0" { return false }
    if host.hasSuffix(".local") || host.hasSuffix(".internal") { return false }
    if host.hasPrefix("10.") || host.hasPrefix("192.168.") || host.hasPrefix("169.254.") { return false }
    return true
  }

  func cached(for address: String?) -> NSImage? {
    guard let address, !address.isEmpty else { return nil }
    return cache.object(forKey: address as NSString)
  }

  func load(_ address: String) async -> NSImage? {
    guard !RunMode.previewing else { return nil }
    if let hit = cache.object(forKey: address as NSString) { return hit }
    if failed.contains(address) { return nil }
    if let existing = inFlight[address] { return await existing.value }
    guard let url = URL(string: address), Self.isSafeLogoURL(url) else {
      failed.insert(address)
      return nil
    }
    let task = Task<NSImage?, Never> {
      var request = URLRequest(url: url, timeoutInterval: 12)
      request.setValue("image/*,image/svg+xml,*/*;q=0.5", forHTTPHeaderField: "Accept")
      guard let (data, response) = try? await Self.session.data(for: request),
        let http = response as? HTTPURLResponse,
        (200..<300).contains(http.statusCode),
        !data.isEmpty, data.count <= Self.maxBytes
      else { return nil }
      return NSImage(data: data)
    }
    inFlight[address] = task
    let image = await task.value
    inFlight[address] = nil
    if let image {
      cache.setObject(image, forKey: address as NSString)
    } else {
      failed.insert(address)
    }
    return image
  }
}

/// App logo tile for any Composio toolkit: uses Brok's bundled vector mark when available,
/// otherwise loads Composio's HTTPS `meta.logo` (SVG or raster) with a monogram fallback.
@MainActor struct ComposioLogoTile: View {
  let slug: String
  let name: String
  var logoURL: String? = nil
  var size: CGFloat = 40
  @State private var remoteImage: NSImage?
  @Environment(\.palette) private var p

  init(slug: String, name: String, logoURL: String? = nil, size: CGFloat = 40) {
    self.slug = slug
    self.name = name
    self.logoURL = logoURL
    self.size = size
    _remoteImage = State(initialValue: ComposioLogoCache.shared.cached(for: logoURL))
  }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
    let shownImage = remoteImage ?? ComposioLogoCache.shared.cached(for: logoURL)
    ZStack {
      if let brand = Brand.app(slug) {
        shape.fill(Palette.light.background)
        BrandLogo(brand, size: size * 0.6, name: name).environment(\.palette, .light)
      } else if let shownImage {
        shape.fill(Palette.light.background)
        Image(nsImage: shownImage)
          .resizable()
          .interpolation(.high)
          .scaledToFit()
          .frame(width: size * 0.64, height: size * 0.64)
      } else {
        shape.fill(p.track)
        Text(String(name.prefix(1)).uppercased())
          .font(UIStyle.font(size * 0.42, weight: .semibold))
          .foregroundStyle(p.ink)
      }
    }
    .frame(width: size, height: size)
    .overlay(shape.strokeBorder(p.line, lineWidth: 1))
    .accessibilityHidden(true)
    .task(id: logoURL) {
      guard Brand.app(slug) == nil else { return }
      if let cached = ComposioLogoCache.shared.cached(for: logoURL) {
        remoteImage = cached
        return
      }
      guard let logoURL, !logoURL.isEmpty else {
        remoteImage = nil
        return
      }
      remoteImage = await ComposioLogoCache.shared.load(logoURL)
    }
  }
}
