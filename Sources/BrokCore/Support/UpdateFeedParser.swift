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

  public init(
    version: SemanticVersion,
    tagName: String,
    title: String,
    releaseNotes: String,
    downloadURL: URL? = nil,
    releasePageURL: URL,
    expectedSHA256: String? = nil,
    isPrerelease: Bool = false,
    publishedAt: Date? = nil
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
  }
}

/// Parses GitHub Releases JSON (`/repos/sam-eer12/brok-bot/releases`) and Sparkle Appcast XML.
public enum UpdateFeedParser {
  public static let githubReleasesURL = URL(string: "https://api.github.com/repos/sam-eer12/brok-bot/releases")!
  public static let appcastURL = URL(string: "https://github.com/sam-eer12/brok-bot/releases/latest/download/appcast.xml")!

  public static func parseGitHubReleases(data: Data) throws -> [BrokReleaseInfo] {
    guard let rawArray = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
      return []
    }
    let iso = ISO8601DateFormatter()
    return rawArray.compactMap { item in
      let draft = (item["draft"] as? Bool) ?? false
      guard !draft,
            let tag = item["tag_name"] as? String,
            let version = SemanticVersion(tag),
            let htmlURLStr = item["html_url"] as? String,
            let htmlURL = URL(string: htmlURLStr)
      else { return nil }

      let isPrerelease = (item["prerelease"] as? Bool) ?? (version.prerelease != nil)
      let name = (item["name"] as? String) ?? tag
      let body = (item["body"] as? String) ?? ""
      let published = (item["published_at"] as? String).flatMap { iso.date(from: $0) }

      let assets = (item["assets"] as? [[String: Any]]) ?? []
      let zipAsset = assets.first {
        let assetName = ($0["name"] as? String ?? "").lowercased()
        return assetName.hasSuffix(".zip") && assetName.contains("brok")
      } ?? assets.first {
        ($0["name"] as? String ?? "").lowercased().hasSuffix(".zip")
      }
      let downloadURL = (zipAsset?["browser_download_url"] as? String).flatMap(URL.init(string:))
      let sha256 = extractSHA256(from: body)

      return BrokReleaseInfo(
        version: version,
        tagName: tag,
        title: name,
        releaseNotes: body,
        downloadURL: downloadURL,
        releasePageURL: htmlURL,
        expectedSHA256: sha256,
        isPrerelease: isPrerelease,
        publishedAt: published
      )
    }
    .sorted { $0.version > $1.version }
  }

  public static func parseAppcastXML(data: Data) -> [BrokReleaseInfo] {
    let parser = AppcastXMLDelegate()
    let xml = XMLParser(data: data)
    xml.delegate = parser
    xml.parse()
    return parser.items.sorted { $0.version > $1.version }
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
