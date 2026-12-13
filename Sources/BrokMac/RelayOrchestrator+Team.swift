import AppKit
import Combine
import CoreGraphics
import BrokKit
import BrokHarness

/// The team: saving it and its hand-offs; adding, renaming and removing assistants and groups;
/// their routes, persona and instructions; and switching between them.
extension RelayOrchestrator {
  // MARK: the team

  func saveTeam() { persist(team, "relay/team.json") }
  static let handoffsFile = "relay/handoffs.json"
  static let macAccessFile = "relay/mac-access.json"
  func saveHandoffs() { persist(handoffLedger, Self.handoffsFile) }
  /// One change to the roster or its teams, applied at once and journaled with the roster before
  /// and after, so Settings can undo it (`undoTeam`). `change` returns nil to refuse. An assistant
  /// that leaves keeps its files in relay/removed until no journal entry can bring it back.
  @discardableResult
  func changeTeam(actor: String = "user", _ summary: String, _ change: (RelayTeam) -> RelayTeam?) -> Bool {
    guard let next = change(team), next != team else { return false }
    let before = team
    team = next
    saveTeam()
    if let id = next.mainProfileID, let level = next.profiles.first(where: { $0.id == id })?.speaksFirst, level != proactiveLevel {
      syncSpeaksFirst(main: level)
    }
    moveProfileFolders(before: before, after: next)
    if let entry = RelayJournal.teamEntry(actor: actor, summary: summary, before: before, after: next) {
      teamJournal = RelayJournal.trimmed(teamJournal + [entry])
      persist(teamJournal, "relay/team-journal.json")
    }
    purgeRemovedProfiles()
    purgeUnusedPictures()
    knownCache = nil
    note(summary, actor == "user" ? .user : .allowed)
    return true
  }
  /// The person undid one change to the roster; the undo is itself journaled, so it can be undone.
  /// False when the roster changed since (undo newer changes first) or the active assistant would go.
  @discardableResult
  func undoTeam(_ entry: RelayJournalEntry) -> Bool {
    guard let restored = RelayJournal.undoneTeam(entry, current: team) else { return false }
    let removed = Set(team.profiles.map(\.id)).subtracting(restored.profiles.map(\.id))
    guard changeTeam("Undid: " + entry.text, { _ in restored }) else { return false }
    for id in removed { endHandoffs(involving: id) }
    return true
  }
  /// Assistants that left the roster move to relay/removed/<id>; those an undo brings back return.
  private func moveProfileFolders(before: RelayTeam, after: RelayTeam) {
    let files = FileManager.default
    let root = browser.library.root
    let removedDir = root.appendingPathComponent("relay/removed", isDirectory: true)
    let beforeIDs = Set(before.profiles.map(\.id)), afterIDs = Set(after.profiles.map(\.id))
    for id in beforeIDs.subtracting(afterIDs) {
      let from = root.appendingPathComponent(before.folder(id), isDirectory: true)
      guard files.fileExists(atPath: from.path) else { continue }
      try? files.createDirectory(at: removedDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      let to = removedDir.appendingPathComponent(id, isDirectory: true)
      try? files.removeItem(at: to)
      try? files.moveItem(at: from, to: to)
    }
    for id in afterIDs.subtracting(beforeIDs) {
      let from = removedDir.appendingPathComponent(id, isDirectory: true)
      let to = root.appendingPathComponent(after.folder(id), isDirectory: true)
      guard files.fileExists(atPath: from.path), !files.fileExists(atPath: to.path) else { continue }
      try? files.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      try? files.moveItem(at: from, to: to)
    }
  }
  /// Files of removed assistants that no journal entry can bring back any more are deleted.
  private func purgeRemovedProfiles() {
    let removedDir = browser.library.root.appendingPathComponent("relay/removed", isDirectory: true)
    guard let ids = try? FileManager.default.contentsOfDirectory(atPath: removedDir.path), !ids.isEmpty else { return }
    let reachable = Set(teamJournal.flatMap { ($0.priorTeam?.profiles ?? []) + ($0.nextTeam?.profiles ?? []) }.map(\.id))
    for id in ids where !reachable.contains(id) {
      try? FileManager.default.removeItem(at: removedDir.appendingPathComponent(id, isDirectory: true))
    }
  }
  /// Pictures in an assistant's folder that it no longer wears and no journal entry can put back
  /// (each pick is saved under a new name, so Undo finds the one before) are deleted, as is one
  /// saved for a change that was then refused.
  private func purgeUnusedPictures() {
    let files = FileManager.default
    let journaled = teamJournal.flatMap { ($0.priorTeam?.profiles ?? []) + ($0.nextTeam?.profiles ?? []) }
    let worn = Set((team.profiles + journaled).compactMap { $0.icon?.pictureFile })
    for profile in team.profiles {
      let folder = browser.library.root.appendingPathComponent(team.folder(profile.id), isDirectory: true)
      for name in (try? files.contentsOfDirectory(atPath: folder.path)) ?? []
      where AssistantIcon.isPictureName(name) && !worn.contains(name) {
        try? files.removeItem(at: folder.appendingPathComponent(name))
      }
    }
  }
  /// Adds an assistant (a profile with its own persona, thread and notes). Refused while
  /// Relay works, like switching.
  func addProfile(_ name: String) -> Bool {
    guard !working, let next = team.adding(name) else { return false }
    return changeTeam("Added assistant \(next.profiles.last?.name ?? name)") { _ in next }
  }
  func renameProfile(_ id: String, to name: String) -> Bool {
    guard let next = team.renaming(id, to: name) else { return false }
    team = next
    saveTeam()
    return true
  }
  /// The one writer of routes (`setProfileRoute`, "All assistants"), saved outside the journal.
  func setRoutes(_ change: (RelayTeam) -> RelayTeam?) -> Bool {
    guard let next = change(team), next != team else { return false }
    team = next
    saveTeam()
    return true
  }
  /// Deletes an assistant and takes it out of every team. Its chats stay in History and its files
  /// wait in relay/removed, so Undo brings it back whole; its open hand-offs end.
  func removeProfile(_ id: String) -> Bool {
    let name = team.profiles.first { $0.id == id }?.name ?? "an assistant"
    guard changeTeam("Deleted assistant \(name)", { $0.removing(id) }) else { return false }
    endHandoffs(involving: id)
    return true
  }
  /// Deletes a team; its assistants stay.
  @discardableResult
  func removeGroup(_ id: String) -> Bool {
    let name = team.teams.first { $0.id == id }?.name ?? "a team"
    return changeTeam("Deleted team \(name)") { $0.removingGroup(id) }
  }
  /// A proposed team after "Create team": the new assistants, each answering to its own name, and
  /// the team. Refused when the roster no longer fits what the card showed.
  func createTeam(_ proposal: TeamProposal, actor: String) throws -> [RelayProfile] {
    var created: [RelayProfile] = []
    let names = proposal.members.map(\.name).joined(separator: ", ")
    let made = changeTeam(actor: actor, "Created team \(proposal.name) with \(names)") { current in
      guard let result = current.addingTeam(proposal) else { return nil }
      created = result.created
      return result.team
    }
    guard made else {
      throw BrokError.invalid("The team no longer fits (a name is taken, or there are too many assistants), so nothing was created.")
    }
    for profile in created { persist(RelayPersona(name: profile.name), team.folder(profile.id) + "/persona.json") }
    return created
  }
  /// An assistant's Main chat. Another assistant's comes from its own state.json, which is written
  /// now when it has none yet, so its chat stays the same from the first hand-off on.
  /// An assistant's Main chat id, without making one: nil before its first chat (for display).
  func existingThread(of profileID: String) -> String? {
    if profileID == team.activeID { return threadID }
    if let cached = mainThreadCache[profileID] { return cached }
    return browser.library.load(State.self, from: team.folder(profileID) + "/state.json")?.threadID
  }
  func mainThread(of profileID: String) -> String {
    if profileID == team.activeID { return threadID }
    let path = team.folder(profileID) + "/state.json"
    // A state.json that does not decode is never written over (`persist` refuses it).
    if let saved = readState(State.self, path) { return saved.threadID }
    let fresh = State()
    persist(fresh, path)
    knownCache = nil
    mainThreadCache[profileID] = fresh.threadID
    return fresh.threadID
  }

  /// Clear only this profile's own conversations. A task it delegated has a separate thread.
  func clearChatHistory(for profileID: String) throws {
    guard let profile = team.profiles.first(where: { $0.id == profileID }) else {
      throw BrokError.invalid("This assistant is no longer available.")
    }
    let active = profileID == team.activeID
    let path = team.folder(profileID) + "/state.json"
    let saved = active ? state : readState(State.self, path)
    guard !isUnreadable(path) else { throw BrokError.invalid(RelayStateFile.words(for: path)) }
    guard var saved else { return }
    let threads = Set([saved.threadID] + (saved.pastThreadIDs ?? []))
    guard team.profiles.allSatisfy({ $0.id == profileID || threads.isDisjoint(with: chatThreads(of: $0.id)) }) else {
      throw BrokError.invalid("A chat belongs to more than one assistant. Its history was kept.")
    }
    // Recheck at confirmation, including a background reply that would post back to this chat.
    guard !(active && replyingHere), ownerRun?.profileID != profileID,
      !threads.contains(where: { agent.hub.run(for: $0) != nil || handoffsStarting.contains($0) || waitsOnPerson(in: $0) }),
      !handoffLedger.records.contains(where: { threads.contains($0.askedIn) && $0.isOpen })
    else { throw BrokError.invalid("Finish or stop \(profile.name)’s current reply before clearing chat history.") }

    // Deleting the active thread creates its replacement via newChat(force:). Rotate an
    // inactive assistant's thread in its own state file without switching the visible chat.
    if !active {
      saved.threadID = UUID().uuidString
      saved.pastThreadIDs = nil
      try browser.library.save(saved, to: path)
    }
    for item in held where threads.contains(item.message.threadID ?? threadID) { discardHeld(item.id) }
    agent.flow.deleteThreads(threads)
    desk.posts.removeAll { threads.contains($0.thread) }
    for thread in threads {
      desk.facts[thread] = nil
      for run in agent.hub.runs where run.spec.threadID == thread { agent.hub.dismiss(run) }
      if let parked = agent.hub.takeParkedEngineTask(thread) { browser.endTask(parked.capability.task) }
      Task { [engines = agent.hub.engines] in await engines.close(ThreadKey(thread)) }
    }
    mainThreadCache[profileID] = active ? threadID : saved.threadID
    knownCache = nil
    otherCurrentCache = nil
    RelayChatRegistry.shared.forget(threads, in: agent)
    if active {
      BrokSurface.main.unread = false
      try browser.library.save(state, to: path)
    }
    try browser.library.save(agent.conversations, to: "sessions/threads.json")
  }
  /// Switching is possible now: no scheduled turn runs, no turn is starting and no message waits
  /// behind a reply (the queue belongs to the chat on screen). The person's own reply goes on in
  /// its chat (`switchTo`), one at a time; any other run there holds the switch, since only that
  /// reply ends through `endOwnerRun`. A queued turn runs in its owner's own chat whichever
  /// assistant is active, so it does not hold a switch.
  var canSwitchAssistant: Bool {
    guard activeScheduled == nil, !sending, !handoffsStarting.contains(threadID), pending.isEmpty || !working else {
      return false
    }
    guard let run else { return true }
    // Words it has not read yet come back to this chat if it ends without reading them.
    guard run.steering.waiting.isEmpty else { return false }
    if let owner = ownerRun { return owner.thread == threadID }
    return run.spec.relay && run.spec.initiator == .relay
  }
  /// Answers with the profile's persona, thread and notes from here on. A reply running in the
  /// chat left goes on there as its owner's (`ownerRun`, as a routine runs in its owner's chat);
  /// what the person sends meanwhile waits for it to end.
  func switchTo(_ id: String) -> Bool {
    guard canSwitchAssistant, let next = team.switching(to: id) else {
      return false
    }
    if run != nil, ownerRun == nil {
      ownerRun = OwnerRun(thread: threadID, profileID: team.activeID)
      ownerPersona = persona
    }
    // A reply going on in its chat keeps its page and brief until it ends (`endOwnerRun`).
    if ownerRun == nil {
      frames.unbindPage(threadID)
      turnBrief = nil
    }
    cancelWelcome()
    // The chat left stays this assistant's Main chat; the board reads it from here on.
    mainThreadCache[team.activeID] = threadID
    // Each assistant keeps the words typed to it and not sent.
    BrokSurface.main.draft = TurnActivity.swapDraft(
      &drafts, leaving: team.activeID, typed: BrokSurface.main.draft, opening: id)
    team = next
    saveTeam()
    state = readState(State.self, dir + "/state.json") ?? State()
    knownCache = nil
    // This assistant's notes and proposals come from the memory store (`refreshNotes`); its tidy
    // proposals and its journal from its own folder.
    notes = []
    tidyProposals = readState([RelayNote].self, dir + "/proposals.json") ?? []
    proposals = tidyProposals
    journal = readState([RelayJournalEntry].self, dir + "/journal.json") ?? []
    persona = readState(RelayPersona.self, dir + "/persona.json") ?? RelayPersona()
    Task { [weak self] in await self?.refreshNotes() }
    capture?.cancel()
    capture = nil
    dropPending()
    // The pane beside the chat redraws for the assistant now answering.
    AssistantInspector.shared.follow(id)
    objectWillChange.send()
    note("Now talking with \(team.activeName)", .user)
    return true
  }

  /// Saves the persona. A change to its standing instructions is journaled like a note change
  /// ("user" from Settings, "relay" after the person allowed its proposal), so it can be undone.
  func updatePersona(_ persona: RelayPersona, actor: String = "user") {
    let before = self.persona.rules
    let clean = persona.sanitized() ?? RelayPersona()
    self.persona = clean
    persist(clean, dir + "/persona.json")
    guard let entry = RelayJournal.instructionEntry(actor: actor, before: before, after: clean.rules) else { return }
    journal = RelayJournal.trimmed(journal + [entry])
    persist(journal, dir + "/journal.json")
  }
  /// Replaces only the standing instructions, keeping the name and the line about the user.
  func updateInstructions(_ rules: String, actor: String = "user") {
    updatePersona(RelayPersona(name: persona.name, about: persona.about, rules: rules), actor: actor)
  }
  /// The daily morning briefing, off by default: one ordinary scheduled request with a fixed id.
  var briefing: Bool {
    get { reminders.contains { $0.id == RelayBriefing.reminderID && $0.paused != true } }
    set {
      objectWillChange.send()
      // Already briefed today (either way): the first 9:00 brief is tomorrow's.
      let now = Date()
      let briefed = proactiveMemory.briefDay == RelayProactive.dayKey(now)
      updateReminders { list in
        list.removeAll { $0.id == RelayBriefing.reminderID }
        if newValue {
          list.append(RelayReminder(
            id: RelayBriefing.reminderID, text: RelayBriefing.text,
            due: RelayUnattended.nextMorning(
              after: briefed ? (Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: now) ?? now) : now),
            repeats: .daily, action: true))
        }
      }
    }
  }
}
