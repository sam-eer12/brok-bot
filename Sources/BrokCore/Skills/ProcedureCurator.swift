import Foundation

/// Curates reusable, PII-free procedural skills into `memory.sqlite` (`learned_skills`).
public actor ProcedureCurator {
  public init() {}

  public func saveLearnedSkill(
    slug: String,
    title: String,
    triggers: [String],
    rawMarkdownSteps: String,
    scopeKind: MemoryScopeKind = .person,
    scopeID: String = "",
    memoryStore: MemoryStore,
    nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
  ) async throws -> LearnedSkillRecord {
    let scrubbedSteps = Self.scrubPII(rawMarkdownSteps)
    let scrubbedTitle = Self.scrubPII(title)
    let record = LearnedSkillRecord(
      scopeKind: scopeKind,
      scopeID: scopeID,
      slug: slug,
      title: scrubbedTitle,
      triggers: triggers.map(Self.scrubPII),
      markdownSteps: scrubbedSteps,
      createdAtMs: nowMs,
      updatedAtMs: nowMs
    )
    try await memoryStore.upsertLearnedSkill(record)
    return record
  }

  /// Scrubs emails, API tokens, phone numbers, and local user home paths before persisting skills.
  public static func scrubPII(_ text: String) -> String {
    var result = text
    let replacements: [(pattern: String, replacement: String)] = [
      // Email addresses
      (#"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, "[EMAIL]"),
      // macOS / Linux home directory usernames
      (#"/Users/[A-Za-z0-9._-]+"#, "/Users/[USER]"),
      (#"/home/[A-Za-z0-9._-]+"#, "/home/[USER]"),
      // Common API keys & bearer tokens
      (#"\b(sk-[A-Za-z0-9_-]{12,}|sk-ant-[A-Za-z0-9_-]{12,}|xai-[A-Za-z0-9_-]{12,}|ghp_[A-Za-z0-9]{12,}|AIza[A-Za-z0-9_-]{12,})\b"#, "[API_KEY]"),
      // Phone numbers (US/international formats with separators)
      (#"(?<!\w)(?:\+?\d{1,3}[\s.-])?(?:\(\d{3}\)|\d{3})[\s.-]\d{3}[\s.-]\d{4}(?!\w)"#, "[PHONE]"),
    ]
    for item in replacements {
      result = result.replacingOccurrences(
        of: item.pattern,
        with: item.replacement,
        options: .regularExpression
      )
    }
    return result
  }
}
