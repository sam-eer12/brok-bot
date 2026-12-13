import AppKit
import Combine
import CoreGraphics
import BrokKit

/// Delegated runs, notes and reminders with their undo, and the hologram's look.
extension RelayOrchestrator {
  // MARK: delegated runs

  func adopt(_ threadID: String, edits: Bool, frame: TurnFrame) { adopt(newChild(threadID, edits: edits, frame: frame)) }
  /// What `adopt` records about the turn of `frame` starting it, taken now for a task that starts later.
  func newChild(_ threadID: String, edits: Bool, frame: TurnFrame) -> (child: Child, owner: String) {
    // The chat whose turn started it: another assistant's while its routine runs there.
    let chat = frame.thread
    let message: String? = chat == state.threadID ? transcript.last(where: { $0.role == "you" })?.id : nil
    return (Child(threadID: threadID, edits: edits, startedAt: Date(), chatID: chat, messageID: message,
                  byPerson: frame.byPerson ? true : nil), frame.acting ?? "")
  }
  func adopt(_ new: (child: Child, owner: String)) {
    var child = new.child
    child.startedAt = Date()
    state.children.removeAll { $0.threadID == child.threadID }
    state.children.append(child)
    childOwners[child.threadID] = new.owner
    if state.children.count > 200 { state.children.removeFirst(state.children.count - 200) }
    save()
    GuideCenter.shared.record(.taskStarted)
  }

  // MARK: notes and reminders

  /// A change to the notes Settings lists (Forget, Undo in the journal, tidy): shown at once,
  /// written to the memory store off the main thread (`applyToMemory`), and journaled.
  func updateNotes(actor: String = "user", _ change: (inout [RelayNote]) throws -> Void) rethrows {
    let before = notes
    var copy = notes
    try change(&copy)
    guard copy != before else { return }
    notes = copy
    applyToMemory(before: before, after: copy)
    let entries = RelayJournal.entries(actor: actor, before: before, after: copy)
    guard !entries.isEmpty else { return }
    journal = RelayJournal.trimmed(journal + entries)
    persist(journal, dir + "/journal.json")
  }
  /// The user undid one journal entry; the undo itself is recorded, so it can be undone too.
  func undo(_ entry: RelayJournalEntry) {
    if entry.isInstruction {
      if let prior = RelayJournal.undoneInstructions(entry, current: persona.rules) { updateInstructions(prior) }
      return
    }
    updateNotes { changed in _ = RelayJournal.undo(entry, in: &changed) }
  }
  func updateReminders(_ change: (inout [RelayReminder]) throws -> Void) rethrows {
    var copy = reminders
    try change(&copy)
    let timed = Set(reminders.filter(\.action).map(\.id))
    reminders = copy
    persist(reminders, "relay/reminders.json")
    // A new timed request: its runs depend on Brok being open, so Open at login is offered.
    if copy.contains(where: { $0.action && !timed.contains($0.id) }) { offerLoginIfUseful() }
  }
  /// One change to one schedule (nil: it is gone, or it was not there), applied at once and
  /// recorded with the schedule as it was, so Settings can undo it. The person's own changes
  /// come here straight from Settings; Brok's come only after the card (RelayToolHost).
  func changeReminder(
    _ id: String, actor: String = "user", _ summary: String, _ change: (inout RelayReminder?) throws -> Void
  ) rethrows {
    let before = reminders.first { $0.id == id }
    var after = before
    try change(&after)
    guard after != before else { return }
    updateReminders { list in
      if let index = list.firstIndex(where: { $0.id == id }) {
        if let after { list[index] = after } else { list.remove(at: index) }
      } else if let after {
        list.append(after)
      }
    }
    // A deleted schedule's missed card goes with it.
    if after == nil { missedRuns.removeAll { $0.id == id } }
    recordChange(RelayScheduleChange(actor: actor, summary: summary, kind: .reminder, itemID: id, reminder: before))
  }
  func recordChange(_ change: RelayScheduleChange) {
    scheduleChanges = RelayScheduleChange.trimmed(scheduleChanges + [change])
    persist(scheduleChanges, "relay/schedule-changes.json")
  }
  /// The user undid one change to a schedule or an alert; the undo is itself recorded, so it can
  /// be undone too.
  func undoSchedule(_ change: RelayScheduleChange) {
    let now = Date()
    switch change.kind {
    case .reminder:
      changeReminder(change.itemID, "Undid: " + change.summary) { current in
        current = change.reminder.map { $0.restored(over: current, now: now) }
      }
    case .watch:
      changeWatch(change.itemID, "Undid: " + change.summary) { current in
        current = change.watch.map { $0.restored(over: current) }
      }
    }
  }
  /// Words for a change summary: a schedule's text, short.
  static func short(_ text: String) -> String { "“\(String(text.prefix(60)))”" }
  // MARK: the hologram's look

  var look: RelayLook { looks.look }
  static let restyleKey = "brok.relay.restyleOnItsOwn"
  static let hologramKey = "brok.relay.hologram"
  /// Unset, the hologram is on, for everyone and whatever ⌥Space is (it is Brok's signature);
  /// Settings › Brok › Look turns it off. It holds still while the window is neither key nor
  /// in the active app (BrokStageEngine), and previews leave it off unless `--ui-hologram`.
  static let hologramDefault = true

  /// Relay may change its look in turns it starts itself (on by default; at most twice a day).
  var restyleOnItsOwn: Bool {
    get {
      #if DEBUG
      if let restyleOverride { return restyleOverride }
      #endif
      return UserDefaults.standard.object(forKey: Self.restyleKey) as? Bool ?? true
    }
    set {
      objectWillChange.send()
      UserDefaults.standard.set(newValue, forKey: Self.restyleKey)
    }
  }
  /// The current turn is one Relay started on its own (a brief, a check-in, a look at a run).
  var ownTurn: Bool { proactiveTurn && working }
  /// Wears `look`. Relay's changes pass its daily limits first; the user's always apply.
  func wear(_ look: RelayLook, by author: RelayLookStore.Author, reason: String? = nil) throws {
    let own = author == .relay && ownTurn
    if author == .relay, let why = looks.refusal(own: own, allowedOnOwn: restyleOnItsOwn, now: Date()) {
      throw BrokError.invalid(why)
    }
    looks.set(look, by: author, own: own, reason: reason)
    persist(looks, "relay/look.json")
  }
  @discardableResult func undoLook() -> Bool {
    guard looks.undo() else { return false }
    persist(looks, "relay/look.json")
    return true
  }
}
