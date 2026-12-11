import Foundation

public struct SemanticVersion: Comparable, Equatable, Codable, Sendable {
  public var major: Int
  public var minor: Int
  public var patch: Int
  public var prerelease: String?

  public init(major: Int, minor: Int, patch: Int, prerelease: String? = nil) {
    self.major = major
    self.minor = minor
    self.patch = patch
    self.prerelease = prerelease?.isEmpty == true ? nil : prerelease
  }

  public init?(_ raw: String) {
    var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.lowercased().hasPrefix("v") {
      trimmed = String(trimmed.dropFirst())
    }
    let plusParts = trimmed.split(separator: "+", maxSplits: 1)
    let coreAndPre = String(plusParts[0]).split(separator: "-", maxSplits: 1)
    let nums = String(coreAndPre[0]).split(separator: ".").compactMap { Int($0) }
    guard nums.count >= 2 && nums.count <= 3 else { return nil }
    self.major = nums[0]
    self.minor = nums[1]
    self.patch = nums.count == 3 ? nums[2] : 0
    self.prerelease = coreAndPre.count == 2 ? String(coreAndPre[1]) : nil
  }

  public var description: String {
    let base = "\(major).\(minor).\(patch)"
    return prerelease.map { "\(base)-\($0)" } ?? base
  }

  public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
    if lhs.major != rhs.major { return lhs.major < rhs.major }
    if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
    if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
    switch (lhs.prerelease, rhs.prerelease) {
    case (nil, nil): return false
    case (nil, .some): return false
    case (.some, nil): return true
    case (.some(let l), .some(let r)):
      return l.localizedStandardCompare(r) == .orderedAscending
    }
  }
}

public enum UpdateCheckFrequency: String, Codable, CaseIterable, Sendable, Identifiable {
  case onLaunch = "on_launch"
  case daily
  case weekly
  case manual

  public var id: String { rawValue }

  public var label: String {
    switch self {
    case .onLaunch: return "On Launch"
    case .daily: return "Daily"
    case .weekly: return "Weekly"
    case .manual: return "Manual Only"
    }
  }

  public var intervalSeconds: TimeInterval? {
    switch self {
    case .onLaunch: return 0
    case .daily: return 24 * 60 * 60
    case .weekly: return 7 * 24 * 60 * 60
    case .manual: return nil
    }
  }
}

public struct BrokReleaseInfo: Codable, Equatable, Sendable {
  public var version: SemanticVersion
  public var tagName: String
  public var title: String
  public var releaseNotes: String
  public var downloadURL: URL?
  public var releasePageURL: URL
  public var expectedSHA256: String?
  public var isPrerelease: Bool
  public var publishedAt: Date?
  public var assetName: String?
  public var assetSize: Int64?
  public var checksumsURL: URL?

  public init(
    version: SemanticVersion,
    tagName: String,
    title: String,
    releaseNotes: String,
    downloadURL: URL? = nil,
    releasePageURL: URL,
    expectedSHA256: String? = nil,
    isPrerelease: Bool = false,
    publishedAt: Date? = nil,
    assetName: String? = nil,
    assetSize: Int64? = nil,
    checksumsURL: URL? = nil
  ) {
    self.version = version
    self.tagName = tagName
    self.title = title
    self.releaseNotes = releaseNotes
    self.downloadURL = downloadURL
    self.releasePageURL = releasePageURL
    self.expectedSHA256 = expectedSHA256
    self.isPrerelease = isPrerelease
    self.publishedAt = publishedAt
    self.assetName = assetName
    self.assetSize = assetSize
    self.checksumsURL = checksumsURL
  }
}

/// Parses GitHub Releases JSON (`/repos/sam-eer12/brok-bot/releases`) and Sparkle Appcast XML.
public enum UpdateFeedParser {
  public static let githubRepo = "sam-eer12/brok-bot"
  public static let githubReleasesURL = URL(string: "https://api.github.com/repos/sam-eer12/brok-bot/releases?per_page=10")!
  public static let githubReleasesPageURL = URL(string: "https://github.com/sam-eer12/brok-bot/releases")!
  public static let appcastURL = URL(string: "https://github.com/sam-eer12/brok-bot/releases/latest/download/appcast.xml")!

  #if arch(arm64)
  public static let currentArch = "arm64"
  #elseif arch(x86_64)
  public static let currentArch = "x86_64"
  #else
  public static let currentArch = "universal"
  #endif

  /// Only allows HTTPS downloads from official GitHub release hosts.
  public static func isAllowedGitHubDownloadURL(_ url: URL) -> Bool {
    guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else {
      return false
    }
    return host == "github.com"
      || host == "objects.githubusercontent.com"
      || host == "release-assets.githubusercontent.com"
      || host == "github-releases.githubusercontent.com"
  }

  public static func parseGitHubReleases(
    data: Data,
    preferredArch: String = currentArch
  ) throws -> [BrokReleaseInfo] {
    let json = try JSONSerialization.jsonObject(with: data)
    let rawArray: [[String: Any]]
    if let arr = json as? [[String: Any]] {
      rawArray = arr
    } else if let single = json as? [String: Any] {
      rawArray = [single]
    } else {
      return []
    }
    let iso = ISO8601DateFormatter()
    let archLower = preferredArch.lowercased()
    let otherArch = archLower == "arm64" ? "x86_64" : (archLower == "x86_64" ? "arm64" : "")

    return rawArray.compactMap { item in
      let draft = (item["draft"] as? Bool) ?? false
      guard !draft,
            let tag = item["tag_name"] as? String,
            let version = SemanticVersion(tag),
            let htmlURLStr = item["html_url"] as? String,
            let htmlURL = URL(string: htmlURLStr),
            htmlURL.scheme?.lowercased() == "https"
      else { return nil }

      let isPrerelease = (item["prerelease"] as? Bool) ?? (version.prerelease != nil)
      let name = (item["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
      let title = (name?.isEmpty == false ? name! : tag)
      let body = (item["body"] as? String) ?? ""
      let published = (item["published_at"] as? String).flatMap { iso.date(from: $0) }

      let assets = (item["assets"] as? [[String: Any]]) ?? []
      let zipAssets = assets.filter {
        ($0["name"] as? String ?? "").lowercased().hasSuffix(".zip")
      }
      let zipAsset = zipAssets.first {
        let lower = ($0["name"] as? String ?? "").lowercased()
        return lower.contains("brok") && lower.contains(archLower)
      } ?? zipAssets.first {
        let lower = ($0["name"] as? String ?? "").lowercased()
        return lower.contains("brok") && lower.contains("universal")
      } ?? zipAssets.first {
        let lower = ($0["name"] as? String ?? "").lowercased()
        return lower.contains("brok") && (otherArch.isEmpty || !lower.contains(otherArch))
      } ?? zipAssets.first {
        ($0["name"] as? String ?? "").lowercased().contains("brok")
      } ?? zipAssets.first

      let rawDownloadURL = (zipAsset?["browser_download_url"] as? String).flatMap(URL.init(string:))
      let downloadURL = rawDownloadURL.flatMap { isAllowedGitHubDownloadURL($0) ? $0 : nil }
      let assetName = zipAsset?["name"] as? String
      let assetSize: Int64? = (zipAsset?["size"] as? NSNumber)?.int64Value

      let checksumsAsset = assets.first {
        let lower = ($0["name"] as? String ?? "").lowercased()
        return lower == "sha256sums.txt" || (lower.contains("sha256") && lower.hasSuffix(".txt"))
      }
      let rawChecksumsURL = (checksumsAsset?["browser_download_url"] as? String).flatMap(URL.init(string:))
      let checksumsURL = rawChecksumsURL.flatMap { isAllowedGitHubDownloadURL($0) ? $0 : nil }

      let digestSHA256 = parseAssetDigest(zipAsset?["digest"] as? String)
      let sha256 = digestSHA256 ?? extractSHA256(from: body)

      return BrokReleaseInfo(
        version: version,
        tagName: tag,
        title: title,
        releaseNotes: body,
        downloadURL: downloadURL,
        releasePageURL: htmlURL,
        expectedSHA256: sha256,
        isPrerelease: isPrerelease,
        publishedAt: published,
        assetName: assetName,
        assetSize: assetSize,
        checksumsURL: checksumsURL
      )
    }
    .sorted { $0.version > $1.version }
  }

  /// Picks the newest release strictly greater than `currentVersion`.
  public static func newerRelease(
    currentVersion: String,
    in releases: [BrokReleaseInfo],
    includePrereleases: Bool = false
  ) -> BrokReleaseInfo? {
    guard let current = SemanticVersion(currentVersion) else { return nil }
    return releases
      .filter { includePrereleases || !$0.isPrerelease }
      .sorted { $0.version > $1.version }
      .first { $0.version > current }
  }

  /// Parses a `SHA256SUMS.txt` file (`<64 hex>  <filename>`) for the target asset's checksum.
  public static func parseSHA256Sums(_ text: String, assetName: String) -> String? {
    let target = (assetName as NSString).lastPathComponent.lowercased()
    guard !target.isEmpty else { return nil }
    for rawLine in text.components(separatedBy: .newlines) {
      let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !line.isEmpty, !line.hasPrefix("#") else { continue }
      let parts = line.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
      guard parts.count == 2 else { continue }
      let hash = String(parts[0]).lowercased()
      guard isValidSHA256Hex(hash) else { continue }
      var filename = String(parts[1]).trimmingCharacters(in: .whitespaces)
      if filename.hasPrefix("*") { filename = String(filename.dropFirst()) }
      if (filename as NSString).lastPathComponent.lowercased() == target {
        return hash
      }
    }
    return nil
  }

  public static func parseAppcastXML(data: Data) -> [BrokReleaseInfo] {
    let parser = AppcastXMLDelegate()
    let xml = XMLParser(data: data)
    xml.delegate = parser
    xml.parse()
    return parser.items.sorted { $0.version > $1.version }
  }

  private static func parseAssetDigest(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let hex = trimmed.hasPrefix("sha256:") ? String(trimmed.dropFirst("sha256:".count)) : trimmed
    return isValidSHA256Hex(hex) ? hex : nil
  }

  private static func isValidSHA256Hex(_ hex: String) -> Bool {
    hex.count == 64 && hex.unicodeScalars.allSatisfy {
      ($0.value >= 48 && $0.value <= 57) || ($0.value >= 97 && $0.value <= 102)
    }
  }

  private static func extractSHA256(from notes: String) -> String? {
    guard let regex = try? NSRegularExpression(pattern: #"(?:sha256[:\s=]+)([a-fA-F0-9]{64})"#) else {
      return nil
    }
    let ns = notes as NSString
    guard let match = regex.firstMatch(in: notes, range: NSRange(location: 0, length: ns.length)),
          match.numberOfRanges > 1
    else { return nil }
    return ns.substring(with: match.range(at: 1)).lowercased()
  }
}

private final class AppcastXMLDelegate: NSObject, XMLParserDelegate {
  var items: [BrokReleaseInfo] = []
  private var inItem = false
  private var currentElement = ""
  private var title = ""
  private var descriptionText = ""
  private var shortVersion = ""
  private var link = ""
  private var enclosureURL = ""

  func parser(
    _ parser: XMLParser,
    didStartElement elementName: String,
    namespaceURI: String?,
    qualifiedName qName: String?,
    attributes attributeDict: [String: String] = [:]
  ) {
    currentElement = elementName
    if elementName == "item" {
      inItem = true
      title = ""
      descriptionText = ""
      shortVersion = ""
      link = ""
      enclosureURL = ""
    } else if inItem && elementName == "enclosure" {
      enclosureURL = attributeDict["url"] ?? ""
      if let v = attributeDict["sparkle:shortVersionString"], !v.isEmpty {
        shortVersion = v
      } else if let v = attributeDict["sparkle:version"], !v.isEmpty {
        shortVersion = v
      }
    }
  }

  func parser(_ parser: XMLParser, foundCharacters string: String) {
    guard inItem else { return }
    switch currentElement {
    case "title": title += string
    case "description": descriptionText += string
    case "sparkle:shortVersionString": shortVersion += string
    case "link": link += string
    default: break
    }
  }

  func parser(
    _ parser: XMLParser,
    didEndElement elementName: String,
    namespaceURI: String?,
    qualifiedName qName: String?
  ) {
    if elementName == "item", inItem {
      inItem = false
      let rawVer = shortVersion.trimmingCharacters(in: .whitespacesAndNewlines)
      let fallbackTitleVer = title.trimmingCharacters(in: .whitespacesAndNewlines)
      if let ver = SemanticVersion(rawVer) ?? SemanticVersion(fallbackTitleVer) {
        let dlURL = URL(string: enclosureURL)
        let pageURL = URL(string: link.trimmingCharacters(in: .whitespacesAndNewlines))
          ?? dlURL
          ?? URL(string: "https://github.com/sam-eer12/brok-bot/releases")!
        items.append(BrokReleaseInfo(
          version: ver,
          tagName: "v\(ver.description)",
          title: title.trimmingCharacters(in: .whitespacesAndNewlines),
          releaseNotes: descriptionText.trimmingCharacters(in: .whitespacesAndNewlines),
          downloadURL: dlURL,
          releasePageURL: pageURL,
          isPrerelease: ver.prerelease != nil
        ))
      }
    }
    currentElement = ""
  }
}
