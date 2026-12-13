import AppKit
import Combine
import CoreGraphics
import BrokKit

/// What Relay did (the activity list), learning notes from conversations, and memory tidy.
extension RelayOrchestrator {
  // MARK: what Relay did

  /// One line of what Relay or its runs did, newest last; the last 100 are kept in Relay's
  /// private folder so they are there after a restart (the agent-history ledger is the full record).
  struct Activity: Identifiable, Codable {
    enum How: String, Codable { case auto = "on its own", allowed = "you allowed", declined = "you declined", refused = "not allowed", user = "" }
    var id = UUID()
    var at = Date()
    let text: String
    let how: How
  }

  func note(_ text: String, _ how: Activity.How) {
    activity.append(Activity(text: String(text.prefix(160)), how: how))
    if activity.count > 100 { activity.removeFirst(activity.count - 100) }
    persist(activity, "relay/activity.json")
  }
  static func how(_ decision: AgentHistoryEvent.Decision) -> Activity.How {
    switch decision {
    case .allowedByAutopilot: return .auto
    case .allowedOnce, .alwaysAllowed: return .allowed
    case .denied: return .declined
    }
  }
  static let reportsKey = "brok.relay.reportsFinishedWork"
  /// Relay reports each delegated run when it finishes (one short turn each); on by default.
  var reportsFinishedWork: Bool {
    get { UserDefaults.standard.object(forKey: Self.reportsKey) as? Bool ?? true }
    set {
      objectWillChange.send()
      UserDefaults.standard.set(newValue, forKey: Self.reportsKey)
    }
  }
  /// Learning from quiet chats (SPEC 4.6, `brok.memory.learns` in the gate file): on unless the
  /// person turned it off (Settings › Brok › “Learn from your chats”, or by typing). Each
  /// capture is one request to the person's AI app, at most `RelayLearning.perHour` an hour and
  /// `perDay` a day.
  static let learnsKey = "brok.memory.learns"
  var learnsNotes: Bool {
    get {
      #if DEBUG
      if let learnsOverride { return learnsOverride }
      #endif
      if let chosen = GateSettings.shared.object(forKey: Self.learnsKey) as? Bool { return chosen }
      // An unreadable gate file reads closed (SPEC 8.1, I13): the person's "off" may be in it.
      if GateSettings.shared.unreadable { return false }
      // The old switch (`AssistantMigration.learnsKey`) set to off stays off: on is only the
      // default for an install that never had it.
      return UserDefaults.standard.object(forKey: AssistantMigration.learnsKey) as? Bool ?? true
    }
    set {
      objectWillChange.send()
      GateSettings.shared.set(newValue, forKey: Self.learnsKey)
      if !newValue {
        capture?.cancel()
        capture = nil
      }
    }
  }

  // MARK: learning notes from conversations

  /// The clock's step for learning (memory unit 6b): one capture at a time reads one chat that
  /// has been quiet for `RelayLearning.idleBeforeCapture` and changed since its last capture
  /// (`distilCandidate`), and proposes a few notes, private to the chat's assistant and
  /// unreviewed. Proposals show only when the person asks what Brok remembers. Quiet failure
  /// throughout: learning is opportunistic and never surfaces an error.
  func learnIfIdle(now: Date) {
    guard learnsNotes, !state.paused, !working, capture == nil, memory != nil else { return }
    guard RelayLearning.mayCapture(after: memoryShell.captures ?? [], now: now) else { return }
    guard let pick = distilCandidate(now: now) else { return }
    var shell = memoryShell
    shell.captures = ((shell.captures ?? []) + [now]).filter { now.timeIntervalSince($0) < 86_400 }
    var done = shell.distilled ?? [:]
    done[pick.chat] = pick.lastID
    // The watermarks of chats that are gone go too.
    if done.count > 400 {
      let live = Set(agent.conversations.map(\.id))
      done = done.filter { live.contains($0.key) }
    }
    shell.distilled = done
    memoryShell = shell
    persist(shell, MemoryShellState.path)
    capture = Task { [weak self] in
      await self?.learn(chat: pick.chat, owner: pick.owner, messages: pick.messages)
      self?.capture = nil
    }
  }
  /// The chat the next capture reads: the active assistant's chat on screen and its recent past
  /// chats, and each other assistant's Main chat, when quiet long enough and changed since its
  /// last capture (`RelayLearning.isDue`); the most recently active one first. A chat that is
  /// running now waits.
  private func distilCandidate(now: Date)
    -> (chat: String, owner: String, lastID: String, messages: [AgentMessage])?
  {
    var chats: [(chat: String, owner: String)] = [(chat: threadID, owner: team.activeID)]
    for id in (state.pastThreadIDs ?? []).suffix(20).reversed() { chats.append((chat: id, owner: team.activeID)) }
    for profile in team.profiles where profile.id != team.activeID {
      if let main = knownMainThread(of: profile.id) { chats.append((chat: main, owner: profile.id)) }
    }
    let done = memoryShell.distilled ?? [:]
    var best: (chat: String, owner: String, lastID: String, messages: [AgentMessage], at: Date)?
    for item in chats {
      guard agent.hub.run(for: item.chat) == nil,
        let saved = agent.conversations.first(where: { $0.id == item.chat }), let last = saved.messages.last
      else { continue }
      let lastAt: Date = saved.lastMessageAt ?? saved.updatedAt
      guard RelayLearning.isDue(lastID: last.id, lastAt: lastAt, learnedThrough: done[item.chat], now: now) else { continue }
      if let current = best, current.at >= lastAt { continue }
      best = (chat: item.chat, owner: item.owner, lastID: last.id, messages: saved.messages, at: lastAt)
    }
    guard let best else { return nil }
    return (chat: best.chat, owner: best.owner, lastID: best.lastID, messages: best.messages)
  }
  /// One capture of `chat` for `owner`: its proposals are learned records, private to the owner,
  /// with the chat's personal-read mark and id (for the chat-delete cascade). One the person forgot
  /// or declined before is refused by its tombstone.
  private func learn(chat: String, owner: String, messages: [AgentMessage]) async {
    guard learnsNotes, !state.paused else { return }
    // Brok's own notices (a job's end, with fenced output) and the turns it started itself (a
    // schedule, an alert, a webhook: untrusted text, never the person's words) are not anyone's
    // words to learn from.
    let spoken = RelayAutomatic.personTurns(messages.filter { $0.notice != true }, role: \.role, text: \.text)
    let conversation = RelayLearning.excerpt(spoken.map { message in
      (message.role == "assistant" ? "Brok" : "user", message.text)
    })
    guard conversation.contains(where: { $0.hasPrefix("user: ") }) else { return }
    // Notes with the personal-read mark stay out of the request (the chat itself goes, as before,
    // to the person's own AI app).
    let known = await memoryTexts(owner: owner)
    let now = RelayToolHost.stamp(Date())
    guard let reply = try? await agent.helperRequest(
      RelayLearning.prompt(conversation: conversation, existing: known.unmarked, now: now))
    else { return }
    let fresh = RelayLearning.records(
      RelayLearning.decode(reply), by: owner, chat: chat, personal: agent.readsPersonal(thread: chat), known: known.all,
      waiting: known.waiting, said: conversation)
    guard !fresh.isEmpty else { return }
    let added = await addProposals(fresh)
    guard added > 0 else { return }
    note("Learned \(added) idea\(added == 1 ? "" : "s") from a quiet chat", .auto)
  }
  /// The user kept a proposal. A learned one becomes a kept note of its assistant, still private
  /// to it (`reviewProposal`). A tidy one joins the notes like one Relay was told to remember and
  /// retires the notes it replaces — all one change, so one journal entry shows both.
  func keep(_ proposal: RelayNote) {
    guard tidyProposals.contains(where: { $0.id == proposal.id }) else {
      Task { [weak self] in _ = await self?.reviewProposal(proposal.id, keep: true) }
      note("Kept the learned note “\(String(proposal.text.prefix(60)))”", .user)
      return
    }
    updateNotes(actor: "learning") { notes in
      if let made = try? RelayMemory.remember(proposal.text, quote: proposal.quote, in: &notes, expires: proposal.expires) {
        // Tidy read only notes without the personal-read mark, so its merge has none.
        if noteMarks[made.id] == nil { noteMarks[made.id] = false }
      }
      for id in proposal.replaces ?? [] { RelayMemory.forget(id, in: &notes) }
    }
    updateProposals { $0.removeAll { $0.id == proposal.id } }
    note("Kept the learned note “\(String(proposal.text.prefix(60)))”", .user)
  }
  /// The user discarded a proposal. A learned one leaves a digest (`MemoryTombstone`), so
  /// learning never proposes that fact again.
  func discard(_ proposal: RelayNote) {
    guard tidyProposals.contains(where: { $0.id == proposal.id }) else {
      Task { [weak self] in _ = await self?.reviewProposal(proposal.id, keep: false) }
      return
    }
    updateProposals { $0.removeAll { $0.id == proposal.id } }
  }
  /// Changes the tidy proposals (the profile's proposals.json, from builds that ran a model pass
  /// over the notes); the review list follows.
  func updateProposals(_ change: (inout [RelayNote]) -> Void) {
    let before = Set(tidyProposals.map(\.id))
    var copy = tidyProposals
    change(&copy)
    tidyProposals = copy
    persist(copy, dir + "/proposals.json")
    proposals = proposals.filter { !before.contains($0.id) } + copy
  }

  // MARK: memory tidy

  /// About once a day: exact duplicates collapse on their own (one journal entry). Host rules
  /// only: a model never rewrites facts (SPEC 4.8), so no model pass proposes merges any more.
  func tidyIfDue(now: Date = Date()) {
    guard !state.paused, !working,
      notes.count >= RelayTidy.minimum,
      state.lastTidied.map({ now.timeIntervalSince($0) < RelayTidy.interval }) != true
    else { return }
    state.lastTidied = now
    save()
    // Exact duplicates: the oldest copy wins, the rest go — plain bookkeeping, no model.
    let dupes = RelayTidy.duplicates(in: notes)
    guard !dupes.isEmpty else { return }
    let ids = Set(dupes.flatMap { $0.map(\.id) })
    updateNotes(actor: "tidy") { notes in notes.removeAll { ids.contains($0.id) } }
    note("\(ids.count) duplicate note\(ids.count == 1 ? "" : "s") collapsed", .auto)
  }
}
