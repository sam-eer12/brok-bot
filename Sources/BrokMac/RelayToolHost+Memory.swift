import Foundation
import BrokKit

/// Relay's memory tools: remember, forget, rules and shared memory.
extension RelayToolHost {
  // MARK: memory

  /// remember (SPEC 4.3, 5.2). What the person's words ask to keep applies at once with a
  /// receipt; without such words it is this assistant's idea, kept unreviewed until the person
  /// keeps it. `share` asks for a wider scope, which applies only when the person's words name the
  /// share (else a card). `keep` keeps one of the ideas recall offered, after the person said yes.
  /// A turn nobody typed is refused (`Admission`).
  func remember(_ a: [String: Any]) async throws -> [String: Any] {
    if let id = (a["keep"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
      // Only the person's own yes keeps an idea (SPEC 4.3, R1): `typedWords` is empty in every
      // turn the person did not start, and an idea's text never counts.
      guard MemoryTools.saysKeep(frame.typedWords) else { throw BrokError.invalid(MemoryTools.keepNeedsYes) }
      let idea = try await relay.memoryRecord(id, owner: frame.profile)
      try await admit(.memory, effect: AgentWrite.memoryEffect(), title: "Brok wants to keep a note", detail: String(idea.text.prefix(240)))
      let receipt = try await relay.keepIdea(idea, into: frame.thread)
      relay.note("Kept the note “\(String(idea.text.prefix(60)))”", .auto)
      return ["kept": id, "done": receipt.line]
    }
    guard let text = a["text"] as? String else { throw BrokError.invalid("text is required") }
    var expires: Date?
    if let raw = (a["expires"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
      guard let date = RelayReminder.parse(raw) else {
        throw BrokError.invalid("expires must be an ISO 8601 date such as 2026-11-02")
      }
      expires = date
    }
    var scope: MemoryScope?
    if let raw = (a["share"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
      scope = try shareScope(raw)
    }
    // A wider scope is a share: the person's words must name it. Keeping it to itself is not.
    let wider = scope.map { $0 != .assistant(frame.profile) } ?? false
    let title = wider ? "Brok wants to remember this for more assistants" : "Brok wants to remember this"
    try await admit(wider ? .shareMemory : .memory, effect: AgentWrite.memoryEffect(), title: title, detail: String(text.prefix(240)))
    let saved = try await relay.rememberFact(text, quote: a["quote"] as? String, scope: scope, expires: expires, frame: frame)
    relay.note("Remembered: \(String(text.prefix(80)))", .auto)
    var out: [String: Any] = ["saved": saved.record.id, "text": saved.record.text]
    if let receipt = saved.receipt {
      out["done"] = receipt.line
    } else {
      out["waiting"] = "Kept as an idea, not as a note: it is not used until the person keeps it. Offer it only when they ask what you remember."
    }
    return out
  }

  /// forget: one note by `id`, or up to three by `ids` (SPEC 4.3). The person's turn applies,
  /// with the 10-second Undo; a turn nobody typed is refused.
  func forget(_ a: [String: Any]) async throws -> [String: Any] {
    var wanted: [String] = []
    if let id = (a["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty { wanted.append(id) }
    for id in (a["ids"] as? [String]) ?? [] where !wanted.contains(id) { wanted.append(id) }
    guard !wanted.isEmpty else { throw BrokError.invalid("id is required") }
    guard wanted.count <= 3 else {
      throw BrokError.invalid("Forget at most 3 notes at a time. Ask the person which ones matter most.")
    }
    var records: [MemoryRecord] = []
    for id in wanted {
      let record = try await relay.memoryRecord(id, owner: frame.profile)
      records.append(record)
    }
    let detail = records.map { "“\(String($0.text.prefix(120)))”" }.joined(separator: ", ")
    let title = records.count == 1 ? "Brok wants to forget a note" : "Brok wants to forget \(records.count) notes"
    try await admit(.memory, effect: AgentWrite.memoryEffect(), title: title, detail: detail)
    let receipt = try await relay.forgetFacts(records, into: frame.thread)
    relay.note("Forgot \(records.count == 1 ? "a note" : "\(records.count) notes")", .auto)
    return ["forgotten": wanted, "done": receipt.line]
  }

  /// rule_save (harness v2 unit 1): a rule the person typed holds at once, with a receipt. No
  /// card: the guard is the quote, which must be the person's own words from this turn.
  func saveRule(_ a: [String: Any]) async throws -> [String: Any] {
    guard let rule = a["rule"] as? String else { throw BrokError.invalid("rule is required") }
    guard let quote = a["quote"] as? String else { throw BrokError.invalid(Rules.quoteWordsMissing) }
    try await admit(.memory, effect: AgentWrite.memoryEffect(), title: "Brok wants to keep a rule", detail: String(rule.prefix(240)))
    let saved = try await relay.saveRule(rule, scope: a["scope"] as? String, quote: quote, frame: frame)
    guard let receipt = saved.receipt else { return ["saved": saved.record.id, "already": "That rule is already in force."] }
    relay.note("Rule: \(String(saved.record.text.prefix(80)))", .auto)
    return ["saved": saved.record.id, "rule": saved.record.text, "done": receipt.line]
  }

  /// memory_share: one note to every assistant, to one of the person's teams, or back to this
  /// assistant only (SPEC 4.3). A wider share applies when the person's words name it, else a
  /// card; a learned note, and one from outside content, never goes wider.
  func shareMemory(_ a: [String: Any]) async throws -> [String: Any] {
    guard let id = (a["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
      throw BrokError.invalid("id is required")
    }
    guard let raw = (a["with"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
      throw BrokError.invalid("with is required: everyone, the name of one of the person's teams, or only you")
    }
    let scope = try shareScope(raw)
    let record = try await relay.memoryRecord(id, owner: frame.profile)
    // A note typed by hand is not filtered, but it does not go wider through the model if it fails.
    if let why = SavedText.problem(record.text) { throw BrokError.invalid(why) }
    let narrow = scope == .assistant(record.owner)
    let whom = MemoryTools.whom(scope, in: relay.team)
    try await admit(
      narrow ? .memory : .shareMemory, effect: AgentWrite.memoryEffect(), title: "Brok wants to share a note",
      detail: "\(whom) can use it: \(String(record.text.prefix(200)))")
    let receipt = try await relay.shareFact(record, with: scope, into: frame.thread)
    return ["shared": id, "with": whom, "done": receipt.line]
  }

  /// The scope a `share` or `with` names, or a refusal that says what it may name.
  private func shareScope(_ raw: String) throws -> MemoryScope {
    guard let scope = MemoryTools.scope(with: raw, in: relay.team, assistant: frame.profile) else {
      let teams = relay.team.teams.map(\.name)
      let named = teams.isEmpty ? "" : " Teams: " + teams.joined(separator: ", ") + "."
      throw BrokError.invalid("Share with everyone, one of the person's teams, or only you." + named)
    }
    return scope
  }

  /// One change to Brok itself, by `Admission` (`RelayOrchestrator.admission`): apply goes on, ask
  /// shows the card `gateAgentWrite` shows (a call outside any turn always asks), refuse says why.
  /// `named` is false when the person's words do not name what the change reaches (a routine for
  /// another assistant, a request Brok carries out): then an apply in their own turn asks too.
  func admit(
    _ change: Admission.Change, effect: ApprovalGate.Effect, title: String, detail: String, scheduled: Bool = false,
    named: Bool = true
  ) async throws {
    var verdict = frame.admission(change)
    if verdict == .apply, !named, frame.byPerson { verdict = .ask }
    switch verdict {
    case .apply: return
    case .ask: try await gateAgentWrite(effect, title: title, detail: detail, scheduled: scheduled)
    case .refuse(let words): throw BrokError.invalid(words)
    }
  }
}
