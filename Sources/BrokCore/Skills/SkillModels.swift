import Foundation

public struct TrustedSkill: Codable, Equatable, Identifiable, Sendable {
  public var id: String { slug }
  public var slug: String
  public var name: String
  public var description: String
  public var instructionsMarkdown: String

  public init(slug: String, name: String, description: String, instructionsMarkdown: String) {
    self.slug = slug
    self.name = name
    self.description = description
    self.instructionsMarkdown = instructionsMarkdown
  }

  /// Parses a Markdown skill file with optional `---` YAML frontmatter.
  public static func parse(slug: String, markdown: String) -> TrustedSkill {
    let trimmed = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasPrefix("---") else {
      return TrustedSkill(slug: slug, name: slug, description: "", instructionsMarkdown: trimmed)
    }
    let lines = trimmed.components(separatedBy: .newlines)
    guard lines.count > 2,
          let closingIndex = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" })
    else {
      return TrustedSkill(slug: slug, name: slug, description: "", instructionsMarkdown: trimmed)
    }

    var name = slug
    var description = ""
    for line in lines[1..<closingIndex] {
      let parts = line.split(separator: ":", maxSplits: 1)
      guard parts.count == 2 else { continue }
      let key = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
      let value = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
      if key == "name", !value.isEmpty { name = value }
      if key == "description", !value.isEmpty { description = value }
    }
    let body = lines[(closingIndex + 1)...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    return TrustedSkill(slug: slug, name: name, description: description, instructionsMarkdown: body)
  }
}
