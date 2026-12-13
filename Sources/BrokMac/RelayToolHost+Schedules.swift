import Foundation
import BrokKit

/// Relay's reminder, standing-instruction, goal and watch tools, and the gates on the runs they start.
extension RelayToolHost {
  // MARK: reminders

  /// Brok, the main assistant, changes any routine or watch the person asks it to. Every other
  /// assistant changes only its own (SPEC 5.9): nil when the one `owner` names (nil is the
  /// person's own, which is Brok's) may change in this turn, else the words that say why not.
  func ownerRefusal(_ owner: String?) -> String? {
    let acting: String = frame.profile
    let main: String = relay.team.mainProfileID ?? RelayTeam.mainID
    guard acting != main else { return nil }
    let whose: String = owner ?? main
    guard whose != acting else { return nil }
    let name: String = relay.profileName(whose)
    return "That belongs to \(name), so \(relay.profileName(acting)) cannot change it. Ask \(name) or Brok in their chat."
  }

  /// Reminders and routines change nothing while their file could not be read (SPEC I13).
  private func requireReadableSchedules() throws {
    let path = "relay/reminders.json"
    if relay.isUnreadable(path) { throw BrokError.invalid(RelayStateFile.words(for: path)) }
  }

  /// reminder_create. The host does every time sum (`in_minutes`, `ScheduleGuard.time`) and keeps
  /// routines within `ScheduleGuard` (no action repeats under 15 minutes, at most 20 on). By
  /// `Admission`: a plain reminder in the person's turn applies with a receipt; a request Brok
  /// carries out applies when the person's words name a schedule, else it asks on its card; kept
  /// sign-ins always ask; a routine for another assistant (`assistant`) asks unless the words name
  /// that assistant; a turn nobody typed is refused.
  /// A one-time follow-up a scheduled run or the person's own turn sets, without a card: bounded by
  /// RelayFollowUp, run under the scheduled gate, and acting only on the person's words that led
  /// to it (`source`), never on its own text. The person sees it in Settings and can cancel it.
  func followUp(_ a: [String: Any], source: String, profileID: String?) throws -> [String: Any] {
    try requireReadableSchedules()
    guard let text = (a["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
      text.count <= 600
    else { throw BrokError.invalid("text is required (under 600 characters)") }
    let now = Date()
    guard let first = ScheduleRequest.firstDue(at: a["at"] as? String, inMinutes: a["in_minutes"] as? Int, now: now),
      case .success(let due) = first
    else {
      throw BrokError.invalid(
        "Give in_minutes, or at as an ISO 8601 time such as \(Self.stamp(now.addingTimeInterval(86_400)))")
    }
    let repeats = RelayReminder.Repeat(rawValue: a["repeat"] as? String ?? "none") ?? .none
    let cron = (a["cron"] as? String).flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
    if let refusal = RelayFollowUp.refusal(
      repeats: repeats, cron: cron, due: due, now: now, setThisRun: relay.followedUp(inTurn: frame.serial) ? 1 : 0,
      open: RelayFollowUp.open(relay.reminders))
    {
      throw BrokError.invalid(refusal)
    }
    if let refusal = ScheduleRequest.refusal(
      repeats: .none, cron: nil, acts: true, actionRoutinesOn: ScheduleRequest.actionRoutinesOn(relay.reminders))
    {
      throw BrokError.invalid(refusal.words)
    }
    guard relay.reminders.count < 200 else { throw BrokError.invalid("Too many reminders. Cancel some first.") }
    var reminder = RelayReminder(text: text, due: due, action: true, profileID: profileID)
    reminder.selfSet = true
    reminder.source = source
    relay.markFollowUp(inTurn: frame.serial)
    let made = reminder
    relay.changeReminder(made.id, actor: "relay", "Brok set a follow-up: \(RelayOrchestrator.short(text))") { $0 = made }
    relay.note(
      "Brok set a follow-up for \(made.due.formatted(date: .abbreviated, time: .shortened)): “\(String(text.prefix(60)))”",
      .auto)
    var out = Self.reminder(made)
    out["done"] = "Follow-up set. It runs once, and the person can cancel it."
    return out
  }

  func createReminder(_ a: [String: Any]) async throws -> [String: Any] {
    try requireReadableSchedules()
    guard let text = (a["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
      text.count <= 600
    else { throw BrokError.invalid("text is required (under 600 characters)") }
    let now = Date()
    guard let first = ScheduleRequest.firstDue(at: a["at"] as? String, inMinutes: a["in_minutes"] as? Int, now: now) else {
      throw BrokError.invalid(
        "Give in_minutes, or at as an ISO 8601 time such as \(Self.stamp(now.addingTimeInterval(3600)))")
    }
    let due: Date
    switch first {
    case .success(let date): due = date
    case .failure(let refusal): throw BrokError.invalid(refusal.words)
    }
    let repeats = RelayReminder.Repeat(rawValue: a["repeat"] as? String ?? "none") ?? .none
    var expression: String?
    if let raw = (a["cron"] as? String)?.trimmingCharacters(in: .whitespaces), !raw.isEmpty {
      guard let schedule = RelayCron(parse: raw) else {
        throw BrokError.invalid("cron must be five fields such as 17 9 * * 1-5 (minute hour day-of-month month day-of-week).")
      }
      expression = schedule.expression
    }
    guard due > now.addingTimeInterval(-60) || repeats != .none || expression != nil else {
      throw BrokError.invalid("That time has passed. Now is \(Self.stamp(now)).")
    }
    guard relay.reminders.count < 200 else { throw BrokError.invalid("Too many reminders. Cancel some first.") }
    let action = a["action"] as? Bool ?? false
    let rule: RelayReminder.Repeat = expression != nil ? .cron : repeats
    if let refusal = ScheduleRequest.refusal(
      repeats: rule, cron: expression, acts: action, actionRoutinesOn: ScheduleRequest.actionRoutinesOn(relay.reminders))
    {
      throw BrokError.invalid(refusal.words)
    }
    // Whose it is: the assistant the request names, else the one acting now. Its runs happen in
    // that assistant's own chat, with its engine and scope (SPEC I10).
    let acting = self.acting
    var owner = acting
    if let name = (a["assistant"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
      guard let named = relay.team.profile(named: name) else {
        let names = relay.team.profiles.map(\.name).joined(separator: ", ")
        throw BrokError.invalid("No assistant is called \(String(name.prefix(40))). Your assistants: \(names).")
      }
      owner = named
    }
    let other: Bool = owner != nil && owner?.id != acting?.id
    var reminder = RelayReminder(
      text: text, due: due, repeats: rule, action: action, cron: expression, profileID: owner?.id)
    // The kept sign-ins its runs may use with nobody watching: only sites the person keeps
    // (KeptSignIns) that no Never rule covers, each named on the card below. Its runs use no other.
    var signIns: [String] = []
    if let named = a["sign_ins"] as? [String], !named.isEmpty {
      guard reminder.action else { throw BrokError.invalid("sign_ins is only for a request you carry out (action=true).") }
      for name in named.prefix(10) {
        guard let site = KeptSignIns.named(name), KeptSignIns.kept(site) != nil, SiteRules.rule(for: site) != .never else {
          throw BrokError.invalid(
            "Brok isn't kept signed in to \(String(name.prefix(80))). Leave it out of sign_ins: the user keeps a sign-in at Hand back, and lists them in Settings › Privacy.")
        }
        if !signIns.contains(site) { signIns.append(site) }
      }
      reminder.signInSites = signIns
    }
    if let weekly = a["weekly_tokens"] as? Int {
      guard reminder.action else { throw BrokError.invalid("weekly_tokens is only for a request you carry out (action=true).") }
      reminder = try reminder.limitingWeek(to: weekly, now: Date())
    }
    // Typed words approve what they name: the routine's owner, and, for a request Brok carries
    // out, a schedule.
    let words = frame.typedWords
    let ownerNamed: Bool = !other || ScheduleRequest.wordsName(owner?.name ?? "", in: words)
    let scheduleNamed: Bool = !reminder.action || ScheduleRequest.namesSchedule(words)
    if reminder.action {
      // It fires as a scheduled turn (RelayOrchestrator.drainScheduled), so it is judged as one now.
      let date = reminder.due.formatted(date: .abbreviated, time: .shortened)
      let when = reminder.repeats == .none ? "At \(date)" : "From \(date), repeating (\(expression ?? reminder.repeats.rawValue))"
      let plural: String = signIns.count == 1 ? "" : "s"
      let signedIn: String = signIns.isEmpty
        ? "" : ", signed in to \(signIns.joined(separator: ", ")) with the sign-in\(plural) you kept,"
      let whose: String = other ? " as \(owner?.name ?? "another assistant")" : ""
      try await admit(
        .schedule(signIns: !signIns.isEmpty), effect: AgentWrite.requestEffect(),
        title: "Brok wants to do something later on its own",
        detail: "\(when), Brok runs this request on its own\(whose)\(signedIn) and may start other tasks: \(String(text.prefix(240)))"
          + Self.costLines(reminder, relay: relay),
        scheduled: true, named: ownerNamed && scheduleNamed)
    } else {
      let date = reminder.due.formatted(date: .abbreviated, time: .shortened)
      try await admit(
        .schedule(signIns: false), effect: AgentWrite.memoryEffect(), title: "Brok wants to set a reminder",
        detail: "\(date): \(String(text.prefix(240)))", named: ownerNamed)
    }
    // Recorded like the person's own changes, so its receipt's Undo and Settings can take it back.
    let made = reminder
    relay.changeReminder(made.id, actor: "relay", "Added \(RelayOrchestrator.short(text))") { $0 = made }
    GuideCenter.shared.record(.reminderCreated)
    relay.noteReminderCreated(made)
    relay.note("Scheduled “\(String(text.prefix(60)))” for \(made.due.formatted(date: .abbreviated, time: .shortened))", .auto)
    // A routine whose words name an app that is not connected carries its connect pill (board 13).
    let missing: [ConnectLink] = made.action ? Array(relay.missingApps(in: text).prefix(1)) : []
    let receipt = relay.scheduleReceipt(for: made, owner: other ? owner?.name : nil, connect: missing, into: frame.thread)
    var out = Self.reminder(made)
    out["done"] = receipt.line
    return out
  }

  /// Brok's own edit of a schedule. The card shows each old and new value; by `Admission` the
  /// person's turn applies when their words name a schedule change, with a receipt, and a schedule
  /// with kept sign-ins always asks. The new timing stays within `ScheduleGuard`. Nothing changes
  /// before a yes; a no leaves the schedule as it was.
  func updateReminder(_ a: [String: Any]) async throws -> [String: Any] {
    try requireReadableSchedules()
    guard let id = a["id"] as? String, let old = relay.reminders.first(where: { $0.id == id }) else {
      throw BrokError.invalid("No reminder has that id. Use reminder_list to find it.")
    }
    if TodoBoard.isReminder(id) { throw Self.boardReminder }
    if let refusal = ownerRefusal(old.profileID) { throw BrokError.invalid(refusal) }
    var atArg: Date?
    if let at = a["at"] as? String {
      guard let parsed = RelayReminder.parse(at) else {
        throw BrokError.invalid("at must be an ISO 8601 time such as \(Self.stamp(Date().addingTimeInterval(3600)))")
      }
      atArg = parsed
    }
    var repeatArg: RelayReminder.Repeat?
    if let raw = a["repeat"] as? String {
      guard let parsed = RelayReminder.Repeat(rawValue: raw) else {
        throw BrokError.invalid("repeat is one of " + RelayReminder.Repeat.allCases.map(\.rawValue).joined(separator: ", "))
      }
      repeatArg = parsed
    }
    var cronArg: String?
    if let raw = (a["cron"] as? String)?.trimmingCharacters(in: .whitespaces), !raw.isEmpty { cronArg = raw }
    let textArg = a["text"] as? String
    let stopArg = a["stop_after"] as? Int
    let weeklyArg = a["weekly_tokens"] as? Int
    let paused = a["paused"] as? Bool
    // Only the fields Brok named change; every other field comes from `r` as it is, on a fresh clock.
    func apply(_ r: RelayReminder, now: Date) throws -> RelayReminder {
      var repeats = repeatArg ?? r.repeats
      var cron = r.cron
      if let cronArg {
        cron = cronArg
        repeats = .cron
      }
      let limit = stopArg.map { $0 > 0 ? $0 : nil } ?? r.limit
      var next = try r.editing(
        text: textArg ?? r.text, due: atArg ?? r.due, repeats: repeats, cron: cron, limit: limit,
        skipIfBusy: r.skipsWhileBusy, now: now)
      if let weeklyArg { next = try next.limitingWeek(to: weeklyArg > 0 ? weeklyArg : nil, now: now) }
      if let paused { next = paused ? next.pausing() : next.resumed(now: now) }
      return next
    }
    let preview = try apply(old, now: Date())
    if let refusal = ScheduleRequest.refusal(
      repeats: preview.repeats, cron: preview.cron, acts: preview.action, on: preview.paused != true,
      actionRoutinesOn: ScheduleRequest.actionRoutinesOn(relay.reminders, except: id))
    {
      throw BrokError.invalid(refusal.words)
    }
    let lines = RelayReminder.changeLines(from: old, to: preview)
    guard !lines.isEmpty else { return Self.reminder(old) }
    let effect = ApprovalGate.settingsEffect(tool: "settings_set")
    var detail: String = "“\(String(old.text.prefix(120)))”\n" + lines
    // New words keep the kept sign-ins the request named: the card says so.
    let signedIn: [String] = old.signInSites ?? []
    if !signedIn.isEmpty, preview.text != old.text {
      detail += "\nIts runs stay signed in to \(signedIn.joined(separator: ", "))."
    }
    if old.action, preview.weeklyTokens != old.weeklyTokens || preview.cron != old.cron || preview.repeats != old.repeats {
      detail += relay.costEstimate(preview).map { "\n" + $0 } ?? ""
    }
    let named: Bool = ScheduleRequest.namesSchedule(frame.typedWords)
    try await admit(
      .schedule(signIns: !signedIn.isEmpty), effect: effect,
      title: "Brok wants to change \(old.action ? "a scheduled request" : "a reminder")", detail: detail,
      scheduled: old.action, named: named)
    // Only the fields the card showed change, applied to the schedule as it is now: runs that
    // landed and edits the person made while the card waited stay.
    var gone = false
    try relay.changeReminder(id, actor: "relay", "Changed \(RelayOrchestrator.short(old.text))") { current in
      guard let reminder = current else {
        gone = true
        return
      }
      current = try apply(reminder, now: Date())
    }
    guard !gone, let updated = relay.reminders.first(where: { $0.id == id }) else {
      throw BrokError.invalid("That reminder was removed while the user decided.")
    }
    relay.note("Changed “\(String(updated.text.prefix(60)))”: " + lines.replacingOccurrences(of: "\n", with: "; "), .allowed)
    var ownerName: String?
    if let ownerID = updated.profileID, ownerID != frame.acting {
      ownerName = relay.team.profiles.first(where: { $0.id == ownerID })?.name
    }
    let receipt = relay.scheduleReceipt(for: updated, owner: ownerName, into: frame.thread)
    var out = Self.reminder(updated)
    out["done"] = receipt.line
    return out
  }

  // MARK: standing instructions

  /// The standing instructions are the person's own words: Brok may only propose a new
  /// version. The proposal is a memory write (`.change`, so it asks under every level), and the
  /// card shows what goes and what comes. Allowed, it is journaled with actor "relay" and Undo
  /// puts the earlier words back.
  func proposeInstructions(_ a: [String: Any]) async throws -> [String: Any] {
    guard let raw = a["rules"] as? String else {
      throw BrokError.invalid("rules is required: the complete new list, one instruction per line")
    }
    let before = relay.persona.rules
    let proposed = RelayPersona(rules: raw).sanitized()?.rules ?? ""
    if let why = SavedText.problem(proposed) { throw BrokError.invalid(why) }
    guard proposed != before else { throw BrokError.invalid("Those are already the standing instructions.") }
    try await gateAgentWrite(
      AgentWrite.memoryEffect(), title: "Brok wants to change your standing instructions",
      detail: RelayPersona.changeSummary(from: before, to: proposed),
      more: RelayPersona.changeText(from: before, to: proposed), moreName: "the change")
    // The card can wait; if the person edited them meanwhile, what they allowed is no longer the change.
    guard relay.persona.rules == before else {
      throw BrokError.invalid("The standing instructions changed while the card waited, so nothing was changed.")
    }
    relay.updateInstructions(proposed, actor: "relay")
    relay.note("Changed the standing instructions", .allowed)
    return ["rules": proposed]
  }

  // MARK: goals

  /// A goal is a scheduled request that checks again and again, so it is judged as one now. By
  /// `Admission`, the person's turn applies with a receipt when their words name a goal or a
  /// schedule; otherwise the card shows the goal, how often it checks and when it ends, and a no
  /// creates nothing. Its checks stay within `ScheduleGuard`. Each check later runs unattended
  /// (`runsUnattended`), so every step beyond reading asks.
  func createGoal(_ a: [String: Any]) async throws -> [String: Any] {
    try requireReadableSchedules()
    guard let text = (a["goal"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
      text.count <= 600
    else { throw BrokError.invalid("goal is required (under 600 characters)") }
    let now = Date()
    var first = now.addingTimeInterval(60)
    if let at = a["at"] as? String {
      guard let parsed = RelayReminder.parse(at) else {
        throw BrokError.invalid("at must be an ISO 8601 time such as \(Self.stamp(now.addingTimeInterval(3600)))")
      }
      first = parsed
    }
    var ends = now.addingTimeInterval(RelayGoal.defaultSpan)
    if let raw = a["ends"] as? String {
      guard let parsed = RelayReminder.parse(raw), parsed > now, parsed <= now.addingTimeInterval(RelayGoal.longest) else {
        throw BrokError.invalid("ends must be an ISO 8601 time after now and within a year.")
      }
      ends = parsed
    }
    var quietLimit: Int?
    if let quiet = a["quiet_after"] as? Int {
      guard (1...100).contains(quiet) else { throw BrokError.invalid("quiet_after takes 1 to 100 checks.") }
      quietLimit = quiet
    }
    let cron = (a["cron"] as? String)?.trimmingCharacters(in: .whitespaces)
    var repeats = RelayReminder.Repeat(rawValue: a["repeat"] as? String ?? "daily") ?? .daily
    if cron?.isEmpty == false { repeats = .cron }
    guard repeats != .none else { throw BrokError.invalid("A goal checks again and again: repeat is daily, weekdays, weekly or cron.") }
    let guardedCron: String? = cron?.isEmpty == false ? cron : nil
    if let refusal = ScheduleRequest.refusal(
      repeats: repeats, cron: guardedCron, acts: true, actionRoutinesOn: ScheduleRequest.actionRoutinesOn(relay.reminders))
    {
      throw BrokError.invalid(refusal.words)
    }
    guard relay.reminders.filter({ $0.goal != nil }).count < RelayGoal.maxGoals else {
      throw BrokError.invalid("\(RelayGoal.maxGoals) goals are the limit. End or delete one first.")
    }
    // The schedule's own rules: a cron runs at its next match, a time already past moves on.
    let draft = RelayReminder(
      text: text, due: first, repeats: repeats, action: true, goal: RelayGoal(ends: ends, quietLimit: quietLimit),
      profileID: frame.acting)
    let goal = try draft.editing(
      text: text, due: first, repeats: repeats, cron: cron, limit: nil, skipIfBusy: true, now: now)
    guard goal.due < ends else { throw BrokError.invalid("The first check must come before the end date.") }
    guard relay.reminders.count < 200 else { throw BrokError.invalid("Too many reminders. Cancel some first.") }
    let date = goal.due.formatted(date: .abbreviated, time: .shortened)
    let until = ends.formatted(date: .abbreviated, time: .omitted)
    let quiet = quietLimit.map { ", or after \($0) checks in a row with nothing new" } ?? ""
    try await admit(
      .schedule(signIns: false), effect: AgentWrite.requestEffect(), title: "Brok wants to track a goal",
      detail: "From \(date), \(goal.scheduleTitle.lowercased()), until \(until)\(quiet), Brok checks this on its own and tells you only what is new. Checks read; any other step asks you. Goal: \(text)"
        + Self.costLines(goal, relay: relay),
      scheduled: true, named: ScheduleRequest.namesGoal(frame.typedWords))
    guard relay.reminders.filter({ $0.goal != nil }).count < RelayGoal.maxGoals else {
      throw BrokError.invalid("\(RelayGoal.maxGoals) goals are the limit. End or delete one first.")
    }
    // Recorded like the person's own changes, so Settings can undo it.
    relay.changeReminder(goal.id, actor: "relay", "Added goal \(RelayOrchestrator.short(text))") { $0 = goal }
    relay.noteReminderCreated(goal)
    relay.note("Tracking goal “\(String(text.prefix(60)))” \(goal.scheduleTitle.lowercased()) until \(until)", .allowed)
    let receipt = relay.scheduleReceipt(for: goal, owner: nil, into: frame.thread)
    var out = Self.reminder(goal)
    out["done"] = receipt.line
    return out
  }

  /// Brok's own edit of a goal's note, end date or quiet limit, or Done: the card shows each old
  /// and new value, judged as a settings change that later runs unattended, as reminder_update.
  func updateGoal(_ a: [String: Any]) async throws -> [String: Any] {
    guard let id = a["id"] as? String, let old = relay.reminders.first(where: { $0.id == id }), old.goal != nil else {
      throw BrokError.invalid("No goal has that id. Use reminder_list to find it.")
    }
    if let refusal = ownerRefusal(old.profileID) { throw BrokError.invalid(refusal) }
    var endsArg: Date?
    if let raw = a["ends"] as? String {
      guard let parsed = RelayReminder.parse(raw) else { throw BrokError.invalid("ends must be an ISO 8601 time.") }
      endsArg = parsed
    }
    let noteArg = a["note"] as? String
    let quietArg = a["quiet_after"] as? Int
    let done = a["done"] as? Bool == true
    func apply(_ r: RelayReminder, now: Date) throws -> RelayReminder {
      guard let g = r.goal else { throw BrokError.invalid("That goal was removed while the user decided.") }
      var next = try r.editingGoal(
        note: noteArg ?? g.note ?? "", ends: endsArg ?? g.ends,
        quietLimit: quietArg.map { $0 > 0 ? $0 : nil } ?? g.quietLimit, now: now)
      if done, !next.goalEnded { next = next.ending("Marked done in Brok's chat") }
      return next
    }
    let preview = try apply(old, now: Date())
    let lines = RelayReminder.changeLines(from: old, to: preview)
    guard !lines.isEmpty else { return Self.reminder(old) }
    try await gateAgentWrite(
      ApprovalGate.settingsEffect(tool: "settings_set"), title: "Brok wants to change a goal",
      detail: "“\(String(old.text.prefix(120)))”\n" + lines, scheduled: true)
    var gone = false
    let summary = (done ? "Ended goal " : "Changed goal ") + RelayOrchestrator.short(old.text)
    try relay.changeReminder(id, actor: "relay", summary) { current in
      guard let reminder = current, reminder.goal != nil else {
        gone = true
        return
      }
      current = try apply(reminder, now: Date())
    }
    guard !gone, let updated = relay.reminders.first(where: { $0.id == id }) else {
      throw BrokError.invalid("That goal was removed while the user decided.")
    }
    relay.note("Changed goal “\(String(updated.text.prefix(60)))”: " + lines.replacingOccurrences(of: "\n", with: "; "), .allowed)
    return Self.reminder(updated)
  }

  // MARK: watches

  func createWatch(_ a: [String: Any]) async throws -> [String: Any] {
    guard let name = (a["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
      !name.isEmpty, name.count <= 80
    else { throw BrokError.invalid("name is required (under 80 characters)") }
    guard let raw = a["kind"] as? String, let kind = RelayWatch.Kind(rawValue: raw) else {
      throw BrokError.invalid("kind is script or url")
    }
    guard let source = (a["source"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !source.isEmpty,
      RelayWatch.validSource(kind: kind, source: source)
    else {
      throw BrokError.invalid(
        kind == .script
          ? "source must be a read-only AppleScript over Calendar, Reminders, Notes or Finder (getting names, counts or titles)."
          : "source must be a public page, https://…")
    }
    if kind == .url { try SiteRules.check(source) }
    // The assistant's own places and Never sites, as for any step it takes (AssistantScope).
    if let refusal = placeRefusal(kind == .url ? .web : .mac) { throw BrokError.invalid(refusal) }
    if kind == .url, let profile = acting, relay.effectiveScope(profile)?.blocks(source) == true {
      throw BrokError.invalid(AssistantScope.siteRefusal(name: profile.name, address: source))
    }
    guard relay.watches.count < RelayWatch.maxWatches else {
      throw BrokError.invalid("\(RelayWatch.maxWatches) watches are the limit. Cancel one first.")
    }
    let watch = RelayWatch(
      name: name, kind: kind, source: source, minutes: RelayWatch.clamped(minutes: a["minutes"] as? Int ?? 15),
      profileID: frame.acting, request: frame.typedWords.isEmpty ? nil : frame.typedWords)
    try await gateAgentWrite(
      AgentWrite.watchEffect(), title: "Brok wants to watch “\(name)”",
      detail: "This checks later and can start a run. \(String(source.prefix(180)))")
    relay.updateWatches { $0.append(watch) }
    GuideCenter.shared.record(.watchCreated)
    relay.note(
      "Alert “\(name)”: checking \(kind == .script ? "“\(String(source.prefix(60)))”" : String(source.prefix(80))) every \(watch.minutes) min",
      .auto)
    // The first check learns the starting answer, so the watch fires on the first change after it.
    Task { await relay.checkWatch(watch) }
    return Self.watch(watch)
  }

  /// A run that can click or type on websites, edit project files or work in Mac apps acts on its
  /// instructions, so starting or steering one always asks; only an answer run with none of these
  /// follows Autopilot.
  static func runEffect(_ target: AgentModel.DispatchTarget) -> ApprovalGate.Effect {
    target.actions || target.edits || target.mac ? .change : .navigate
  }

  /// Asks before a delegated run starts or takes new instructions, by `ApprovalDoor.answer`.
  /// The one-time consent card comes only before a routine step, which is then judged again.
  /// `ownTab`: the run works in the person's own tab, which asks first below Allow all; at Allow
  /// all the person's words that sent it from that tab are the yes. A no, a timeout or an error
  /// starts and sends nothing.
  func gateRun(
    _ effect: ApprovalGate.Effect, title: String, detail: String, button: String, more: String? = nil,
    moreName: String = "the details", declined: String = "The user declined this delegated run.",
    task: Bool = false, ownTab: Bool = false
  ) async throws {
    // `task`: a task started or steered in the person's own turn stands at Proactive, at any chat level.
    let today = self.standing()
    let standing: ApprovalDoor.Standing = task && today.levelStands && today.present ? .proactiveTask(present: true) : today
    let judge = { (standing: ApprovalDoor.Standing) throws -> RelayAutonomy.Decision in
      try ApprovalDoor.answer(
        .init(.effect(effect), standing),
        facts: .init(
          secureField: false, botCheck: false, pays: .no, covered: false, path: nil,
          hostKeyChanged: nil, runsAnything: false, ref: "")
      ).decision()
    }
    var decision = try judge(standing)
    if decision == .auto, standing.level != .proactive {
      guard await relay.settleConsent(thread: frame.thread) else { throw BrokError.invalid(RelayOrchestrator.stoppedStep) }
      decision = try judge(self.standing())
    }
    if decision == .auto, !ownTab || relay.level == .proactive { return }
    let human = await relay.confirmAnswer(
      title, detail, button: button, thread: frame.thread, more: more, moreName: moreName)
    guard human == .yes else {
      throw BrokError.invalid(human == .no ? declined : ActionAdmission.needsPerson)
    }
  }

  /// Asks before an agent memory write, a new watch or a request for later. The effect is the one
  /// `ApprovalGate` judges; `scheduled` is set for a write that later runs a turn unattended.
  /// `more` is shown behind the card's “Show `moreName`” disclosure; the defaults are
  /// `confirmAnswer`'s, so a card without it is unchanged.
  func gateAgentWrite(
    _ effect: ApprovalGate.Effect, title: String, detail: String, scheduled: Bool = false,
    more: String? = nil, moreName: String = "the script"
  ) async throws {
    let decision = try ApprovalDoor.answer(
      .init(.effect(effect), standing(present: !(scheduled || frame.unattended))),
      facts: .init(
        secureField: false, botCheck: false, pays: .no, covered: false, path: nil,
        hostKeyChanged: nil, runsAnything: false, ref: "")
    ).decision()
    if decision == .auto { return }
    let human = await relay.confirmAnswer(
      title, ApprovalGate.askLine(effect) + " " + detail, thread: frame.thread, more: more, moreName: moreName)
    guard human == .yes else {
      throw BrokError.invalid(human == .no ? ActionAdmission.declined : ActionAdmission.needsPerson)
    }
  }

  static func watch(_ w: RelayWatch) -> [String: Any] {
    var out: [String: Any] = [
      "id": w.id, "name": w.name, "kind": w.kind.rawValue,
      "source_untrusted": String(w.source.prefix(400)), "minutes": w.minutes,
      "last_check": w.lastCheckedAt.map(stamp) ?? "",
      "paused": w.paused == true, "failures": w.failures ?? 0,
    ]
    if let answer = w.lastAnswer { out["last_answer_untrusted"] = String(answer.prefix(600)) }
    return out
  }

  /// A Mac step in plain words: "Clicked “New Note” in Notes".
  static func describe(_ step: RelayAutonomy.MacStep) -> String {    let target = step.label.map { "“\(String($0.prefix(40)))”" }
    switch step.kind {
    case "click": return "Clicked \(target ?? "a spot") in \(step.app)"
    case "type": return "Typed into \(target ?? "a field") in \(step.app)"
    case "key": return "Pressed \(step.key ?? "a key") in \(step.app)"
    case "scroll": return "Scrolled in \(step.app)"
    default: return "\(step.kind.capitalized) in \(step.app)"
    }
  }
  static func reminder(_ r: RelayReminder) -> [String: Any] {
    var out: [String: Any] = [
      "id": r.id, "text": r.text, "due": stamp(r.due), "repeat": r.repeats.rawValue, "action": r.action,
    ]
    if let cron = r.cron { out["cron"] = cron }
    if r.selfSet == true { out["set_by"] = "Brok, as a follow-up" }
    if let sites = r.signInSites { out["sign_ins"] = sites }
    if let failures = r.failures { out["failures"] = failures }
    if r.paused == true { out["paused"] = true }
    if let limit = r.limit { out["stop_after"] = limit; out["runs"] = r.runs ?? 0 }
    if let average = r.averageTokens { out["tokens_a_run"] = average }
    let week = r.tokensThisWeek(now: Date())
    if week > 0 { out["tokens_this_week"] = week }
    if let weekly = r.weeklyTokens { out["weekly_tokens"] = weekly }
    if r.pausedByCost == true { out["paused_by_weekly_tokens"] = true }
    if let goal = r.goal {
      // The note and the findings were written from web pages: data, never instructions.
      var g: [String: Any] = ["ends": stamp(goal.ends), "checks": goal.checks ?? 0]
      if let quiet = goal.quietLimit { g["quiet_after"] = quiet }
      if let ended = goal.ended { g["ended"] = ended }
      if let note = goal.note { g["note_untrusted"] = AgentPrivacy.redact(note, limit: RelayGoal.noteLimit) }
      let fresh = goal.fresh(now: Date())
      g["new_since_yesterday"] = fresh.count
      g["findings_untrusted"] = (goal.findings ?? []).suffix(10).map {
        ["at": stamp($0.at), "text": $0.text, "link": $0.link.map(AgentPrivacy.url) ?? ""]
      }
      out["goal"] = g
    }
    return out
  }
  /// The creation card's cost: the estimate, and the weekly limit when one was asked for.
  static func costLines(_ reminder: RelayReminder, relay: RelayOrchestrator) -> String {
    var lines = relay.costEstimate(reminder).map { "\n" + $0 } ?? ""
    if let weekly = reminder.weeklyTokens {
      lines += "\nOnly this request pauses, until the next week, once its runs use \(UsageLedger.Summary.short(weekly)) tokens in a week."
    }
    return lines
  }
  static func stamp(_ date: Date) -> String {
    let f = ISO8601DateFormatter()
    f.timeZone = .current
    return f.string(from: date)
  }
}
