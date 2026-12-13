import AppKit
import Combine
import CoreGraphics
import BrokKit

/// Relay, the assistant summoned from anywhere (RelayPanel). Its Main chat is one Brok thread
/// whose turns run as Anywhere runs of the chosen harness with Relay's tools (RelayToolHost), so
/// every harness policy, file guard, capability and history record applies to it unchanged.
///
/// Autopilot (off by default, confirmed once) lets Relay act without "Allow once" for steps that
/// RelayAutonomy judges ordinary. Password fields, password managers and Brok itself stay out
/// of reach; sending, deleting, paying and Full access still ask. A scheduled run never uses
/// Autopilot. The kill switch stops Relay, every run it started, and its scheduled requests.
@MainActor final class RelayOrchestrator: ObservableObject {
  static var shared: RelayOrchestrator?
  /// A Relay turn may wait on its delegated runs; the idle limit still ends a stuck CLI.
  static let limits = RunLimits(hard: 60 * 60, idle: 10 * 60)

  struct State: Codable {
    var threadID = UUID().uuidString
    /// Threads Relay started, newest last, with the access each was given.
    var children: [Child] = []
    var paused = false
    /// The last memory tidy pass, so it runs about once a day.
    var lastTidied: Date?
    /// Brok's earlier chats, oldest first, from before it kept one conversation (History reads
    /// them; none becomes the conversation again). Optional, so a
    /// state.json written before it decodes and keeps the current chat.
    var pastThreadIDs: [String]?
  }
  struct Child: Codable, Equatable {
    var threadID: String
    var edits: Bool
    var startedAt: Date
    /// The chat of Brok's that started it, where its card stays. Optional, so a state.json
    /// written before it decodes (those tasks show in the strip only).
    var chatID: String?
    /// The message that started Brok's turn which started it: its card sits after that turn.
    /// Optional, like `chatID`; a card without it sits above the chat's messages.
    var messageID: String?
    /// Brok started it, and last sent it new work, in a turn the person started: only then may a
    /// standing yes (RoutineGrants) answer its routine steps. Optional, so older state decodes
    /// (nil: never).
    var byPerson: Bool? = nil
  }
  /// A question Relay's tools put to the user, answered in Brok's chat (or an alert when it is
  /// not on screen). The title says exactly what will happen; the detail what follows from it.
  struct Approval: Identifiable {
    struct GrantOffer {
      let site: String
      let forTask: () -> Void
      let always: () -> Void
      /// The lasting choice in other words than a site's routine steps ("Always allow reads from
      /// Notion"), with its help; nil keeps the site's words.
      var alwaysTitle: String? = nil
      var alwaysHelp: String? = nil
      /// False leaves "For this task" out: the offer is only once or always.
      var offersTask = true
    }
    var id = UUID()
    let title: String
    let detail: String
    /// Allow or Start.
    let button: String
    /// The negative answer's words: Decline, or what the card offers instead (Stay).
    var decline = "Decline"
    /// The thread of the run that asked: Brok's own chat or a task it started.
    let threadID: String?
    /// The exact script, under “Show the script” (or a plugin's arguments, under “Show the
    /// details”: `moreName` names which).
    var more: String? = nil
    var moreName = "the script"
    /// Shown open, not behind “Show”: a page tool's exact arguments are part of the question.
    var moreOpen = false
    /// The Mac app a script reaches, for the card's Automation line.
    var app: String? = nil
    /// The site a page step acts on (the brief's Waiting on you).
    var site: String? = nil
    var automation: AutomationState? = nil
    /// False when `automation` is only what Brok remembers (macOS cannot say while the app is
    /// closed): a remembered denial still offers Allow.
    var automationLive = true
    /// A screenshot with the spot marked (click_point): part of the question, shown on the card.
    var picture: NSImage? = nil
    /// When the card was shown, and when it was reminded. A day with no answer is a no. A deferred
    /// card rebuilt after a relaunch keeps the time it was first asked.
    var askedAt = Date()
    var remindedAt: Date?
    /// The effect the gate judged, when the asker knows it: only a voice-eligible one can be
    /// allowed by voice in a call (nil needs a click).
    var effect: ApprovalGate.Effect? = nil
    /// A proposed team (Import file; no tool sets it since team_make saves with no card): the card lists every member and
    /// its instructions, and Change… edits the draft before Create team answers.
    var proposal: TeamProposalDraft? = nil
    /// A routine step's standing yeses (RoutineGrants): Allow for this task and Always on the site,
    /// each recorded, then answered yes. nil for every hard stop.
    var grants: GrantOffer? = nil
    /// Asked only because Brok asks before every step: Only risky steps would have let it go
    /// ahead, so the card offers that switch in place (with its confirmation).
    var routine = false
    /// Brok asks about itself (which AI app it thinks with), not a step of work: the brief's
    /// “Waiting on you” leaves it out, since the card already shows where it was asked.
    var aboutBrok = false
    /// A person step's card (PersonStep): it holds no call, and it moves with its task (R12).
    var personStep = false
    /// Settable only so a preview's synthetic cards can close when answered (`previewAnswerable`).
    var answer: (ApprovalGate.HumanAnswer) -> Void
  }
  /// The team a proposal card holds, which Change… may edit before the card is answered; the
  /// roster it was shown for, so the answer still holds only for that roster.
  final class TeamProposalDraft {
    var proposal: TeamProposal
    let shown: RelayTeam
    /// Import file: the card's words and the quiet-start note.
    let imported: Bool
    init(proposal: TeamProposal, shown: RelayTeam, imported: Bool = false) {
      self.proposal = proposal
      self.shown = shown
      self.imported = imported
    }
  }
  /// An approval once answered: the card collapses to one line.
  struct AnsweredApproval: Identifiable, Equatable {
    let id: UUID
    let title: String
    let allowed: Bool
    let at: Date
    let threadID: String?
    /// Answered by voice in a call: the line says so.
    var byVoice = false
  }
  /// A form Relay asked for mid-turn (ask_user): answered in the panel, or it times out and
  /// Relay carries on.
  struct QuestionForm: Identifiable {
    let id = UUID()
    let title: String
    let questions: [RelayQuestion]
    /// The person's message that started the turn, and its chat: where the answered form shows.
    var after: String? = nil
    var threadID: String? = nil
    /// When it was asked: the dock above the composer shows asks oldest first.
    var askedAt = Date()
    /// The user's answers, or nil when the wait timed out.
    let answer: ([String: String]?) -> Void
  }
  /// A form the person answered, shown in the chat as one small chip per answer after the
  /// message that started its turn (this launch only, as answered approvals are).
  struct AnsweredQuestion: Identifiable, Equatable {
    /// One question and what the person said; nil when they skipped it.
    struct Item: Equatable {
      let question: String
      let answer: String?
      /// The choices it offered, so a chip can change the answer from the same list.
      var choices: [String] = []
    }
    let id: UUID
    let items: [Item]
    let at: Date
    let threadID: String?
    let after: String?
    /// The person's side in words, for VoiceOver (RelayAsk.summary).
    var summary: String {
      let said = items.compactMap { item in item.answer.map { "\(item.question): \($0)" } }
      return said.isEmpty ? "Skipped" : said.joined(separator: ". ")
    }
  }

  @Published var state: State
  /// A visible empty chat can say hello independently of background check-ins. Its dedicated
  /// tool-free helper never occupies a task slot or blocks a person's first message.
  @Published var welcoming = false
  let welcome = BrokWelcome()
  /// The active assistant's notes as Settings lists them, newest last: a read of the shared
  /// memory store (`refreshNotes`, RelayMemoryShell.swift). Set only there and by `updateNotes`.
  @Published var notes: [RelayNote]
  /// Notes waiting for the user's review: the active assistant's learned proposals in the memory
  /// store, then the tidy proposals (`tidyProposals`). Set only by the memory shell.
  @Published var proposals: [RelayNote] = []
  @Published var reminders: [RelayReminder]
  /// Change-watches: quiet reads on an interval that wake Relay only when the answer changes.
  @Published var watches: [RelayWatch] = []
  /// Every change to the notes, so the user can undo one (RelayJournal). The memory shell adds
  /// the entries for the changes Brok's tools make.
  @Published var journal: [RelayJournalEntry] = []
  /// Every change to a reminder, scheduled request or alert, so the user can undo one.
  @Published var scheduleChanges: [RelayScheduleChange] = []
  /// Who Relay is, in the user's own words (Settings › Relay).
  @Published var persona: RelayPersona = RelayPersona()
  /// The roster of assistants; the active one answers ⌥Space. Schedules, watches and the
  /// user's reminders are shared; persona, thread and notes belong to a profile.
  @Published var team: RelayTeam = RelayTeam.fresh() {
    didSet {
      if team.activeID != oldValue.activeID || team.active?.route != oldValue.active?.route { cancelWelcome() }
    }
  }
  /// The folder of the active profile's own files.
  var dir: String { team.folder(team.activeID) }
  /// Every change to the roster and its teams, shared by all assistants, so the person can undo
  /// one (relay/team-journal.json).
  @Published var teamJournal: [RelayJournalEntry] = []
  /// Hand-offs between assistants and their counters (relay/handoffs.json, 0600): the limits live
  /// here, in host state the model cannot edit, and survive a relaunch.
  @Published var handoffLedger = HandoffLedger()
  /// Chats waiting on Accessibility, and those whose grant came (relay/mac-access.json, MacAccessCard.swift).
  @Published var macAccess = MacAccessWait()
  /// While a card waits: the 2-second check and the observer of Brok becoming active.
  var macAccessWatch: Task<Void, Never>?
  var macAccessActive: NSObjectProtocol?
  /// The Main chats a hand-off is being dispatched into right now, so none starts twice.
  var handoffsStarting: Set<String> = []
  /// Every hand-off's room and sealed packet (relay/rooms, RelayRooms.swift).
  private(set) lazy var rooms = Rooms(folder: browser.library.root.appendingPathComponent(Rooms.path))
  /// The assistant each delegated task started under (thread → profile id; "" for a scheduled
  /// turn of the person's own), so its scope holds after a switch. This launch only.
  var childOwners: [String: String] = [:]
  /// The other assistants' Main chats, read once from their state.json for the board
  /// (`knownMainThread`); never written here.
  var mainThreadCache: [String: String] = [:]
  /// The team whose header was clicked last: its lead (or first member) answers ⌥Space, and the
  /// Brok header names the team. Cleared when another assistant is opened on its own.
  @Published var activeTeamID: String? = UserDefaults.standard.string(forKey: RelayOrchestrator.activeTeamKey) {
    didSet {
      if activeTeamID != oldValue { cancelWelcome() }
      Self.setSetting(activeTeamID ?? "", forKey: Self.activeTeamKey)
    }
  }
  static let activeTeamKey = "brok.relay.activeTeam"
  /// The turn now running was started by the person's own message. Anything else (a check-in, a
  /// report, a scheduled request, a webhook, a hand-off result) is the lower trust class: it cannot
  /// create or change assistants or teams, or hand work on (`startedByPerson`).
  var personTurn = false
  /// The person's own words in the turn now running, as they sent them (`turn`): the admission
  /// rule reads them (`TypedConsent`, through `typedWords`) only while `startedByPerson`.
  var personWords: String?
  /// What the assistant tools keep for this launch: each chat's receipts and lines, open asks,
  /// owned links, proposals and the way back (RelayAssistantTools.swift, RelayAsks.swift,
  /// RelayLinks.swift).
  private(set) lazy var desk = AssistantDesk()
  private(set) lazy var research = makeResearchCoordinator()
  /// Words typed to each assistant and not sent, by assistant: this launch only (`switchTo`).
  var drafts: [String: String] = [:]
  /// Messages the user sent while Relay was working; they go with its next turn.
  @Published var pending: [String] = []
  /// Each chat's first reply the person had not read when it came back on screen: the Unread line
  /// sits above it (`RelayReading.swift`).
  @Published var unreadFrom: [String: String] = [:]
  /// One read mark per chat: the newest reply the person had on screen (`chatRead`).
  var chatReadMarks: [String: String] = [:]
  /// A message Brok could not answer yet (no AI app, or offline), with the chips that rode with
  /// it. It sends by itself when what held it clears within 30 minutes (`HeldMessage`), else it
  /// waits for Send now or Discard. Kept in relay/held.json (its words, time and reason; a chip
  /// that rode with it is not), so a quit or a restart never loses it. A turn the AI app's usage
  /// limit stopped is held here too (`holdLimited`), with its chat and reset time kept as well.
  struct Held: Identifiable, Equatable {
    var message: HeldMessage
    var attachments: [BrokAttachment] = []
    /// The tab the message carried (its page chip), kept with it in memory only.
    var page: BrokPage? = nil
    /// In-memory origin, like the page and attachments. Restored held messages default to false
    /// rather than counting a later automatic retry as a new in-window message.
    var inWindow = false
    /// Paired-app requests are not evidence that the person used Brok.
    var userMessage = true
    /// A usage-limit hold Brok sends by itself, once, at `message.resetsAt` (UsageLimit.plan).
    var waits = false
    /// It was already sent again from a usage-limit hold: met again, it never goes by itself.
    var retried = false
    /// A scheduled run held for the limit: the run is queued again, with its own origin, rather
    /// than sent as a message. In memory only; a quit records it as missed (`missHeldRuns`).
    var scheduled: ScheduledTurn? = nil
    var id: String { message.id }
  }
  /// AI apps whose usage limit stopped a turn, by provider id, until their reset (an hour when
  /// they named none). Brok moves a held chat only to an AI app that is not on this list.
  var limitedApps: [String: Date] = [:]
  /// Assistants moved off a usage limit, until they go back (`restoreAfterLimit`).
  var limitFailovers = LimitFailovers() {
    didSet { if Self.persists, limitFailovers != oldValue { persist(limitFailovers, Self.limitFailoversFile) } }
  }
  /// What each provider's own signals said about its usage (`tallyUsage`).
  var usageTally = UsageTally() {
    didSet { if Self.persists, usageTally != oldValue { persist(usageTally, Self.usageTallyFile) } }
  }
  /// Chats whose last turn parked on a secure card: a usage limit there keeps its hold (`noteSecureCard`).
  var cardThreads: Set<String> = []
  /// The reset time each limited AI app named, by provider id; none when it named none.
  var namedLimitResets: [String: Date] = [:]
  /// What Brok last offered a usage-limit hold (held id to route id; empty when nothing else
  /// could answer, so its row asks to connect another AI app). It offers a hold again only when
  /// something new can answer, so a Stay is never asked twice for the same app.
  @Published var elsewhereOffered: [String: String] = [:]
  /// AI apps a held message just failed on after a move, by provider id, until this time: the
  /// next move skips them, so a chain of failures never comes back round to the same app.
  var failedApps: [String: Date] = [:]
  static let failedAppWait: TimeInterval = 10 * 60
  /// How long an AI app counts as limited when its answer named no reset time.
  static let unnamedLimitWait: TimeInterval = 60 * 60
  @Published var held: [Held] = [] {
    didSet {
      guard held != oldValue else { return }
      if Self.persists { persist(held.filter { $0.scheduled == nil }.map(\.message), "relay/held.json") }
      let ids = Set(held.map(\.id))
      if elsewhereOffered.keys.contains(where: { !ids.contains($0) }) { elsewhereOffered = elsewhereOffered.filter { ids.contains($0.key) } }
      scheduleHeldTick()
      scheduleUsageTick()
    }
  }
  #if DEBUG
  /// Checks hold a message as `holdLimited` does, without a run that met the limit.
  func holdForChecks(_ item: Held) { held.append(item) }
  func limitForChecks(_ provider: Provider, until: Date?) { noteLimited(provider, until: until) }
  #endif
  /// The held messages of the chat on screen: a usage-limit hold stays with its own chat.
  var heldHere: [Held] { held.filter { $0.message.threadID == nil || $0.message.threadID == threadID } }
  /// The AI app a usage-limit hold's chat thinks with, by its saved record (so a restored hold
  /// names it too).
  func limitApp(_ item: Held, now: Date = Date()) -> String {
    // The app whose limit holds it: the one with this reset time, else the one that resets first.
    // The chat's own app can be another by now (a move to an app that then needed a sign-in).
    let live = limitedApps.filter { $0.value > now }
    if let reset = item.message.resetsAt,
      let named = live.first(where: { abs($0.value.timeIntervalSince(reset)) < 1 }) ?? live.min(by: { $0.value < $1.value }) {
      return Provider(rawValue: named.key).name
    }
    return agent.conversations.first { $0.id == item.message.threadID }?.provider.name ?? "Your AI app"
  }
  /// One wake-up at the earliest reset time a usage-limit hold waits for (`continueAtReset`).
  var usageTick: DispatchWorkItem?
  func scheduleUsageTick(now: Date = Date()) {
    usageTick?.cancel()
    usageTick = nil

    guard let due = held.filter(\.waits).compactMap(\.message.resetsAt).min() else { return }
    let item = DispatchWorkItem { [weak self] in self?.continueAtReset() }
    usageTick = item
    // Wall time: a reset hours away still lands on time after the Mac slept through it.
    DispatchQueue.main.asyncAfter(wallDeadline: .now() + max(0, due.timeIntervalSince(now)) + 1, execute: item)
  }
  /// One wake-up at the moment the oldest waiting held message turns 30 minutes old, so its line
  /// turns to “You asked this earlier” and its chip to “Not sent” without any clock running.
  var heldTick: DispatchWorkItem?
  func scheduleHeldTick(now: Date = Date()) {
    heldTick?.cancel()
    heldTick = nil
    guard let due = held.map({ $0.message.at.addingTimeInterval(HeldMessage.window) }).filter({ $0 > now }).min() else { return }
    let item = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.objectWillChange.send()
      self.scheduleHeldTick()
    }
    heldTick = item
    DispatchQueue.main.asyncAfter(deadline: .now() + due.timeIntervalSince(now) + 1, execute: item)
  }
  /// The line after a held message went: “Connected. Answering your message now.” It goes with
  /// the next message.
  @Published var heldNotice: String?
  var heldWatch: AnyCancellable?
  /// The line after a Stop (F5): the reply stopped while tasks go on, a bare “stop” while idle,
  /// or Stop Everything. It goes with the next message or New chat.
  @Published var stopNotice: RelayStopNotice?
  @Published var approvals: [Approval] = []
  /// Answered approvals of this chat, shown collapsed until the next message or New chat.
  @Published var answered: [AnsweredApproval] = []
  /// The one-time “Brok goes ahead with routine steps” card is waiting for its answer.
  @Published var consentWaiting = false
  /// Steps waiting on that card, each with the thread whose run asked (Brok's chat or a task).
  var consentWaiters: [(thread: String?, waiter: CheckedContinuation<Bool, Never>, id: UUID)] = []
  /// ask_user forms waiting in the panel.
  @Published var questionForms: [QuestionForm] = []
  /// Ideas Brok suggested on its own (a check-in's IDEA lines), newest last, six at most, until
  /// done or set aside (this launch).
  @Published var ideas: [RelayProactive.Idea] = []
  /// Do it: Brok is asked to go ahead; the idea leaves the list. The idea's words were written
  /// by a check-in from what it read (mail, reminders, runs), so they ride with the message as an
  /// attachment, untrusted data, and never as the person's typed words, which can count as their
  /// consent to a change (`typedWords`, TypedConsent). Each step still asks as usual.
  func doIdea(_ idea: RelayProactive.Idea) {
    ideas.removeAll { $0.id == idea.id }
    let from: String = idea.source.map { "\nWhere it came from: " + $0 } ?? ""
    let note = BrokAttachment(title: "Brok's idea", icon: "lightbulb", body: idea.text + from)
    ask("Go ahead with the idea you suggested (attached).", attachments: [note])
  }
  /// Not now: the idea leaves the list.
  func dismissIdea(_ idea: RelayProactive.Idea) { ideas.removeAll { $0.id == idea.id } }
  /// The forms answered this launch, newest last (at most 30).
  @Published var answeredQuestions: [AnsweredQuestion] = []
  /// Reminders that came due, shown in the panel until dismissed.
  @Published var dueReminders: [RelayReminder] = []
  /// Scheduled runs that came due while the Mac slept, Brok was closed or stopped, or a usage
  /// limit held them, one per schedule, each waiting in Brok's chat (and the ⌥Space bar) for
  /// Run now or Skip. Kept in relay/missed.json, so a quit or restart does not lose one.
  @Published var missedRuns: [RelayMissedRun] = [] {
    didSet {
      if Self.persists, missedRuns != oldValue { persist(missedRuns.map(\.saved), Self.missedFile) }
    }
  }
  private static let missedFile = "relay/missed.json"
  /// When Stop Everything began holding every request (distant past when Brok launched
  /// stopped); the first tick after Resume reads it to word what came due meanwhile.
  var stoppedSince: Date?
  /// The Mac waking: the clock looks for missed runs at once rather than at its next step.
  private var wakeWatch: AnyCancellable?
  /// A line under a reminder Brok just set: what happens to it while Brok is closed.
  enum ReminderNotice: Equatable {
    /// A plain reminder, and macOS has not been asked about notifications yet.
    case allowNotifications
    /// A plain reminder, and notifications are off for Brok.
    case notificationsOff
    /// A request (Brok does something then) while nothing keeps Brok running; `when` reads
    /// “at 9:00 AM”.
    case keepRunning(when: String)
    /// The user chose Keep Brok in the menu bar from that line.
    case keptInMenuBar
  }
  @Published var reminderNotice: ReminderNotice?
  /// Plain reminders macOS showed while Brok was closed, with the time each showed: that
  /// occurrence comes due without a second notification.
  var shownWhileClosed: [String: Date] = [:]
  /// A turn Relay runs on its own: a scheduled request, or a watch that fired. They queue until
  /// Relay is idle and never cut into the user's turns.
  struct ScheduledTurn: Equatable {
    let reminder: RelayReminder
    let initiator: AgentHistoryRun.Initiator
    /// The assistant whose schedule or watch this is: the turn works with its scope. nil is the
    /// person's own (a webhook, a schedule from Settings).
    var profileID: String? = nil
    /// Queued again from a usage-limit hold: met again, it is missed, never held twice.
    var retried = false
    /// Its row in the work ledger (relay/work.sqlite), once written; nil when the ledger is not
    /// open, so the turn queues in memory only, as before the ledger.
    var ledgerID: Int64? = nil
    /// The owned link whose delivery this turn reads (`enqueueLink`); nil for every other turn.
    var linkID: String? = nil
    /// The alert whose change this turn reports: its tokens land on that alert's history.
    var watchID: String? = nil
    /// Its request in the step journal, once it ran: a run queued again (a usage-limit hold, an
    /// interruption) is the same request sent again (`StepJournal`). In memory only.
    var journal: String? = nil
  }
  /// The turns waiting to run, a read of the queued rows of the work ledger (`queueWork`).
  @Published var scheduledQueue: [ScheduledTurn] = []
  /// The scheduled turn running now.
  var activeScheduled: ScheduledTurn?
  /// The ledger row of the scheduled turn the person's message stopped (`finishWork` queues it
  /// again once).
  var interruptedWork: Int64?
  /// Counts turns, so a follow-up is one per turn (RelayFollowUp).
  var turnSerial = 0
  /// `turnSerial` of each turn that set its follow-up; serials never repeat in a launch.
  private var followedUp: Set<Int> = []
  /// One-time yeses from deferred cards (RelayDeferred): each answers one exact card once.
  var oneTimeGrants: [RelayDeferred.Grant] = []
  /// Watches whose check is running right now.
  var checking: Set<String> = []
  @Published var lastError: String?
  @Published var sending = false
  /// The person's messages on their way to the AI app, with the moment Send was pressed: the chat
  /// shows them and the trail from then, before the run exists. Gone once the turn has started
  /// or could not.
  struct Outgoing: Equatable {
    let threadID: String
    let messages: [AgentMessage]
    let at: Date
  }
  @Published var outgoing: Outgoing?
  /// The messages on their way in the chat on screen.
  var outgoingHere: Outgoing? { outgoing?.threadID == threadID ? outgoing : nil }
  /// When Send was pressed for the newest turn the person started, by its first message: that
  /// turn's trail counts from the press, not from the run's start a moment later.
  var sendPressed: (message: String, at: Date)?
  /// Messages a turn that could not start left in the chat: they read "Not sent" until the
  /// person's next message.
  @Published var unsent: Set<String> = []
  /// An approval, a question or the consent card waits on the person for `thread`'s turn: its
  /// trail stands still until they answer.
  func waitsOnPerson(in thread: String) -> Bool {
    approvals.contains { $0.threadID == nil || $0.threadID == thread }
      || questionForms.contains { $0.threadID == nil || $0.threadID == thread }
      || consentWaiters.contains { $0.thread == nil || $0.thread == thread }
  }
  /// Whether the ⌥Space panel is on screen (the bar; its triage and look previews use this).
  var panelVisible: () -> Bool = { false }
  /// Whether Brok's chat is on screen where the user can answer it: the column is shown, the
  /// app is active, and the main window is key and not covered. Approvals show inline then.
  var chatOnScreen: () -> Bool = { false }
  /// Brok's chat is in an open window, even one behind another app: a card there is seen when
  /// the user comes back. Once neither it nor the ⌥Space bar shows a card, it moves to an alert.
  var chatShown: () -> Bool = { false }
  /// Brings the panel forward (a reminder that came due). Only with ⌥Space on.
  var showPanel: () -> Void = {}
  /// Shows the ⌥Space bar without taking the keyboard, holding the cards that wait (an approval
  /// or a question while Brok is out of view). Allowed with ⌥Space off.
  var showForAnswer: () -> Void = {}
  /// Brok's window is in front and key, though its chat may not be on screen: a card waits in
  /// the chat, the slim line and the row say so, and nothing switches by itself.
  var windowKey: () -> Bool = { false }
  /// The frontmost app's frontmost window covers its screen (a full-screen app): only a
  /// notification, never the bar over it.
  var frontFullScreen: () -> Bool = { false }
  /// Brok's chat is on screen and uncovered, though another app is in front.
  var chatVisible: () -> Bool = { false }
  /// Some screen can show the ⌥Space bar; when none can, the alert is the last resort.
  var screenAvailable: () -> Bool = { !NSScreen.screens.isEmpty }
  /// The Mac is online (`NetworkMonitor`; the offline preview says no).
  var networkOnline: () -> Bool = { BrokSurface.online(NetworkMonitor.shared.online) }
  /// Where a question for the user shows now (`ApprovalPlacement`).
  func answerPlacement() -> ApprovalPlacement {
    ApprovalPlacement.place(chatOnScreen: chatOnScreen(), barShown: panelVisible(), windowKey: windowKey(),
                            frontFullScreen: frontFullScreen(), screenAvailable: screenAvailable(), chatVisible: chatVisible())
  }
  /// Cards and forms the user put off (Later, or the bar put away) or that lost their place: they
  /// wait in Brok's chat, and nothing brings them up again by itself.
  @Published var deferred: Set<UUID> = []
  /// The waiting cards and forms wait in Brok's chat from now on (Later; the bar put away).
  func deferWaiting() {
    if consentWaiting { consentDeferred = true }
    let ids = Set(approvals.map(\.id)).union(questionForms.map(\.id))
    guard !ids.isSubset(of: deferred) else { return }
    deferred.formUnion(ids)
  }
  /// The one-time card waits in the chat, put off (as `deferred` is for cards and forms).
  var consentDeferred = false
  /// The one-time card's notification went (once while it waits).
  var consentNotified = false
  /// Plays a state of the look on the hologram (look_show); true when it is on screen.
  var previewLook: (String, Double) -> Bool = { _, _ in false }

  let agent: AgentModel
  let browser: BrowserModel
  private(set) lazy var tools = RelayToolHost(relay: self)
  var clock: Task<Void, Never>?
  var capture: Task<Void, Never>?

  // MARK: shared memory (its logic is in RelayMemoryShell.swift)

  /// Brok's shared memory (relay/memory/memory.sqlite), once it is open. It opens once, off the
  /// main thread (`openMemory`); nil while it opens, in UI previews and when it could not open.
  var memory: OffMain<MemoryStore>?
  /// The open of the memory store, so a tool or a turn waits for it rather than failing.
  var memoryOpening: Task<Void, Never>?
  /// The memory block of the turn being sent (`prepareMemory`): `RelayPrompt.volatile` reads it.
  var turnMemory: String?
  /// The rules in force for the turn being sent (`prepareMemory`, RelayRules.swift): first in `RelayPrompt.volatile`.
  var turnRules: String?
  /// The person's correction for the turn being sent (`Rules.correction`), taken from `corrections`.
  var turnCorrection: String?
  /// Per chat, words the person sent while a turn ran there (`noteCorrection`): the next turn takes them.
  var corrections: [String: String] = [:]
  /// The turn now running brought outside text in (a page, a file, a task's reply, an app's data)
  /// or carried a page or a file: a typed remember then stays with its assistant (`MemoryTurn`).
  /// Each running turn's frame (TurnFrame.swift): Brok's tools read the calling turn's.
  var frames = TurnFrames()
  /// Per chat, the Mac apps and computers the person's latest message there named with "@", and
  /// those the person allowed on a card since (`MacUse`). Each message the person sends replaces
  /// it. In memory only: after a relaunch every use asks again.
  var macGrants: [String: Set<MacUse>] = [:]
  /// Per chat, the uses the person said no to on a card since their latest message: not asked again.
  var macDeclines: [String: Set<MacUse>] = [:]
  /// The Undo of each setting changed from the chat (`setting_change`). In memory: after a relaunch
  /// its receipts' Undo refuses.
  var settingsLedger = SettingsLedger()
  /// The chat whose Get to know you turn is running: check-ins are offered there when it ends.
  var checkInsAfterTurn: String?

  #if DEBUG
    /// Every tool Brok's own turns called, in order, for a live check to read.
    var toolsCalledForChecks: [String] = []
  #endif
  /// The personal-read mark of each note the Settings list showed this launch, by id, so a note
  /// that Undo puts back keeps it. A note whose mark is not known is marked.
  var noteMarks: [String: Bool] = [:]
  /// Tidy proposals (RelayTidy), kept in the active profile's proposals.json. Learned proposals
  /// are records in the memory store.
  var tidyProposals: [RelayNote] = []
  /// What the memory shell keeps between launches (relay/memory/shell.json): the move of the old
  /// notes, and each chat's last capture.
  var memoryShell = MemoryShellState()
  /// Each assistant's count of its own notes, from the last read (`refreshNotes`, `noteCount`).
  var memoryCounts: [String: Int] = [:]

  // MARK: the work ledger (relay/work.sqlite, `workFile`)

  /// The work ledger, once it is open and the launch recovery ran (`openWork`, off the main
  /// thread). nil while it opens, in UI previews and when it could not open: then scheduled turns
  /// queue in memory only, as before the ledger.
  var work: OffMain<WorkLedger>?
  /// The open and the launch recovery, which every run waits for.
  var workOpening: Task<Void, Never>?
  /// The open finished, or never started (previews): the clock may fire scheduled requests.
  var workReady = false
  /// Requests whose ledger rows are being written now, so a second Run now waits for the first.
  var writing: [String] = []
  /// The clock's runs that came due are being written to the ledger: the next tick waits.
  var writingDue = false
  /// Moves on at each Stop Everything, so a ledger write still landing is dropped, not queued.
  var workEpoch = 0
  var actionEpoch: Int { workEpoch }
  /// A scheduled turn running in another assistant's Main chat (`drainScheduled`): that chat and
  /// its owner, from its hand-over until it ends. While it is set, Brok's tools answer for that
  /// chat (`turnThread`), and Brok starts no other turn of its own (`working`).
  struct OwnerRun: Equatable {
    let thread: String
    let profileID: String
  }
  @Published var ownerRun: OwnerRun?
  /// The persona of `ownerRun`'s assistant, read once when its turn starts (RelayPrompt.stable).
  var ownerPersona: RelayPersona?
  /// Relay state files that did not decode: nothing writes them (`persist`), as To do writes
  /// nothing over an unreadable todo.json (SPEC I13).
  var unwritable: Set<String> = []

  static let providerKey = "brok.relay.provider"
  static let autopilotKey = "brok.relay.autopilot"
  static let enabledKey = "brok.relay.enabled"
  static let summonKey = "brok.relay.summonKey"
  static let killKey = "brok.relay.killKey"
  /// "Keep Brok in the menu bar when you close this window": the status item and staying alive
  /// after the window closes, without the global shortcuts. Always in effect while ⌥Space is on.
  static let menuBarKey = "brok.assistant.menuBar"
  static var menuBar: Bool {
    get { UserDefaults.standard.bool(forKey: menuBarKey) }
    set { UserDefaults.standard.set(newValue, forKey: menuBarKey) }
  }
  /// UI previews and checks never write the user's settings or library migrations.
  static let persists = !RunMode.automated && !RunMode.stress
  /// Writes a setting the user changed from the window (the column's ×, ⌘J). Under a preview or
  /// a check it changes only the volatile argument domain the preview's defaults live in, so the
  /// view still follows and the user's own settings stay as they are.
  static func setSetting(_ value: Any, forKey key: String) {
    let defaults = UserDefaults.standard
    guard !persists else {
      defaults.set(value, forKey: key)
      return
    }
    var volatile = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
    volatile[key] = value
    defaults.setVolatileDomain(volatile, forName: UserDefaults.argumentDomain)
  }
  /// `--ui-brok-ready` (and the seeded `--ui-relay` chat): previews draw Brok as connected to
  /// an AI app without making one available, so a preview still reports no providers.
  static let previewHint: HintID? = {
    guard CommandLine.arguments.contains("--ui-preview"),
      let i = CommandLine.arguments.firstIndex(of: "--ui-hint"), i + 1 < CommandLine.arguments.count else { return nil }
    return HintID(rawValue: CommandLine.arguments[i + 1])
  }()
  static let previewGuide = CommandLine.arguments.drop(while: { $0 != "--ui-guide" }).dropFirst().first
  static let previewReady = CommandLine.arguments.contains("--ui-preview") && previewGuide != "no-ai"
    && (CommandLine.arguments.contains("--ui-brok-ready") || previewHint != nil || previewBarHeld == .offline
      || (previewSeeded && !CommandLine.arguments.contains("--ui-relay-no-ai")))
  /// `--ui-brok-bar-held [offline]`: why the bar's message is held (no AI app unless `offline`,
  /// which draws Brok connected and the Mac offline).
  static let previewBarHeld: HeldMessage.Reason? = {
    let arguments = CommandLine.arguments
    guard arguments.contains("--ui-preview"), arguments.contains("--ui-brok-bar-held") else { return nil }
    return arguments.drop(while: { $0 != "--ui-brok-bar-held" }).dropFirst().first == "offline" ? .offline : .noAI
  }()
  /// Previews that seed Brok's chat: `--ui-relay`, and the quit and close questions, whose
  /// window behind must agree with what they ask.
  static let previewSeeded = CommandLine.arguments.contains("--ui-preview")
    && (["--ui-relay", "--ui-brok-chat", "--ui-brok-quit-guard", "--ui-brok-close-guard", "--ui-brok-paused-by-update",
         "--ui-brok-busy", "--ui-brok-stop-reply", "--ui-brok-notify-card", "--ui-brok-task-cards",
         "--ui-brok-toast", "--ui-brok-direct-needs", "--ui-brok-stop-idle", "--ui-brok-bar-reply", "--ui-hint",
         "--ui-brok-bar-approval", "--ui-brok-waiting", "--ui-brok-offline", "--ui-agents-schedules", "--ui-automations", "--ui-waiting",
         "--ui-brok-automatic", "--ui-question", "--ui-ideas", "--ui-session-status", "--ui-session-report", "--ui-finish-rows", "--ui-chat-top", "--ui-brok-reply",
         "--ui-decision-dock", "--ui-mac-access-card"]
      .contains { CommandLine.arguments.contains($0) } || previewSide)
  /// The `brok-side` preview: a page with Brok beside it, on a chat already under way.
  static let previewSide = CommandLine.arguments.drop(while: { $0 != "--ui-preview" }).dropFirst().first == "brok-side"
  /// The page chip's previews (on `brok-side`): `--ui-brok-page-chip` (a new chat beside the
  /// page, with the chip and its first-time line), `--ui-brok-page-text` (⌥⌘E's chip with the
  /// page text), `--ui-brok-private` (a private tab: “Private tab · not shared”), and
  /// `--ui-brok-do-here` (“Work in this tab?” waiting). Only in memory.
  static let previewPageChat = CommandLine.arguments.contains("--ui-preview")
    && ["--ui-brok-page-chip", "--ui-brok-page-text", "--ui-brok-private"].contains { CommandLine.arguments.contains($0) }
  static let previewDoHere = CommandLine.arguments.contains("--ui-preview") && CommandLine.arguments.contains("--ui-brok-do-here")

  /// "Ask Brok from any app with ⌥Space": the global shortcuts and the menu bar item. The
  /// assistant itself works in the window whether or not this is on.
  #if DEBUG
  /// Checks turn Relay on here, never in the user's defaults.
  static var enabledOverride: Bool?
  #endif
  static var enabled: Bool {
    get {
      #if DEBUG
      if let enabledOverride { return enabledOverride }
      #endif
      return UserDefaults.standard.bool(forKey: enabledKey)
    }
    set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
  }
  #if DEBUG
  /// Checks set Autopilot here, never in the user's defaults.
  var autopilotOverride: Bool?
  /// Checks set the check-in level and note suggestions here.
  var proactiveOverride: RelayProactive.Level?
  var learnsOverride: Bool?
  /// Checks answer approvals here instead of the panel or an alert.
  var confirmOverride: ((String, String) -> Bool)?
  /// Checks answer the alert fallback here (by title) instead of showing one.
  var alertOverride: ((String) -> Bool)?
  #endif
  /// “Brok asks before”: Only risky steps lets routine steps go ahead (RelayAutonomy).
  /// A scheduled run is never that case: it asks even when the saved level would auto-run.
  var runsUnattended: Bool { activeScheduled != nil }
  /// The person's own words behind the running scheduled turn (UnattendedAuthority): the
  /// request's or goal's text as they approved it, or a self-set follow-up's `source`; in a
  /// check-in, the last message they typed in this chat; for an alert, what they typed when
  /// creating it. nil for a link, the brief, a resume turn, or no scheduled turn: those may only ask.
  var turnAuthority: String? {
    if checkingIn { return lastRequest[threadID] }
    if let turn = activeScheduled, turn.initiator == .watch, let id = turn.watchID {
      return watches.first { $0.id == id }?.request
    }
    guard let turn = activeScheduled, turn.initiator == .scheduled, turn.linkID == nil, turn.watchID == nil,
      turn.reminder.id != RelayBriefing.reminderID, !RelayDeferred.isResume(turn.reminder.id)
    else { return nil }
    // A one-time request has left the list once it fired; its running copy holds the same words.
    let reminder = reminders.first { $0.id == turn.reminder.id } ?? turn.reminder
    return reminder.selfSet == true ? reminder.source : reminder.text
  }
  /// Whether the running scheduled turn's words name this action.
  func wordsCover(_ effect: ApprovalGate.Effect, targets: [String]) -> Bool {
    (runsUnattended || checkingIn) && UnattendedAuthority.covers(request: turnAuthority, effect: effect, targets: targets)
  }
  /// Whether those words cover a Mac app step: reading only (`UnattendedAuthority.passive`).
  func wordsCover(_ effect: ApprovalGate.Effect, place: String?) -> Bool {
    (runsUnattended || checkingIn) && UnattendedAuthority.covers(request: turnAuthority, effect: effect, place: place)
  }
  /// Whether those words cover a step on a web page: reading, and on a site they name a plain
  /// click or key move (`UnattendedAuthority.covers(request:effect:site:)`).
  func wordsCover(_ effect: ApprovalGate.Effect, site: String?) -> Bool {
    (runsUnattended || checkingIn) && UnattendedAuthority.covers(request: turnAuthority, effect: effect, site: site)
  }
  /// A one-time yes from a deferred card waits in this chat (RelayDeferred).
  func grantWaits(thread: String?) -> Bool {
    let now = Date()
    return oneTimeGrants.contains { $0.action.thread == (thread ?? threadID) && $0.until > now }
  }
  /// Whether the turn `serial` already set its one follow-up.
  func followedUp(inTurn serial: Int) -> Bool { followedUp.contains(serial) }
  func markFollowUp(inTurn serial: Int) { followedUp.insert(serial) }
  /// The assistant whose schedule or watch the running scheduled turn is; nil for none, or for
  /// the person's own.
  var scheduledProfileID: String? { activeScheduled?.profileID }
  /// The kept sign-ins the running scheduled request's creation card named, as the saved request
  /// names them now (a Sign out takes a site off it), or as the running copy does once a one-time
  /// request has left the list; none for a watch, a webhook or a request that named none.
  var scheduledSignInSites: Set<String> {
    guard let active = activeScheduled else { return [] }
    let live: RelayReminder = reminders.first { $0.id == active.reminder.id } ?? active.reminder
    return Set(live.signInSites ?? [])
  }
  /// A kept sign-in ended (TaskStores.end): no scheduled request names those sites any more, nor
  /// any copy of one (running, queued, held for the usage limit or missed), so keeping a site again
  /// never revives a copy taken before the Sign out.
  func forgetSignInSites(_ sites: Set<String>) {
    if let active = activeScheduled { activeScheduled = Self.strip(sites, fromTurn: active) }
    let queue: [ScheduledTurn] = scheduledQueue.map { Self.strip(sites, fromTurn: $0) }
    if queue != scheduledQueue { scheduledQueue = queue }
    for i in held.indices {
      guard let turn = held[i].scheduled else { continue }
      let stripped: ScheduledTurn = Self.strip(sites, fromTurn: turn)
      if stripped != turn { held[i].scheduled = stripped }
    }
    let missed: [RelayMissedRun] = missedRuns.map { (run: RelayMissedRun) -> RelayMissedRun in
      RelayMissedRun(reminder: Self.strip(sites, from: run.reminder), why: run.why)
    }
    if missed != missedRuns { missedRuns = missed }
    // The copies Undo keeps lose those sites too, so undoing an older change never brings back
    // a sign-in that ended since.
    let changes: [RelayScheduleChange] = scheduleChanges.map { (change: RelayScheduleChange) -> RelayScheduleChange in
      var copy = change
      if let kept = change.reminder { copy.reminder = Self.strip(sites, from: kept) }
      return copy
    }
    if changes != scheduleChanges {
      scheduleChanges = changes
      persist(scheduleChanges, "relay/schedule-changes.json")
    }
    let named: Bool = reminders.contains { Self.strip(sites, from: $0) != $0 }
    guard named else { return }
    updateReminders { list in
      for i in list.indices { list[i] = Self.strip(sites, from: list[i]) }
    }
  }
  /// `reminder` without the kept sign-ins in `sites`.
  private static func strip(_ sites: Set<String>, from reminder: RelayReminder) -> RelayReminder {
    guard let named = reminder.signInSites else { return reminder }
    let left: [String] = named.filter { !sites.contains($0) }
    var copy: RelayReminder = reminder
    copy.signInSites = left.isEmpty ? nil : left
    return copy
  }
  private static func strip(_ sites: Set<String>, fromTurn turn: ScheduledTurn) -> ScheduledTurn {
    ScheduledTurn(
      reminder: strip(sites, from: turn.reminder), initiator: turn.initiator, profileID: turn.profileID,
      retried: turn.retried, ledgerID: turn.ledgerID, watchID: turn.watchID, journal: turn.journal)
  }

  /// What started the running scheduled turn; Mail, Messages and connected apps are never used
  /// by a webhook's turn (Connections, ComposioApps).
  var scheduledInitiator: AgentHistoryRun.Initiator? { activeScheduled?.initiator }
  /// The running turn came from the person's own message: only such a turn may propose a team or
  /// hand work to another assistant.
  var startedByPerson: Bool { personTurn && activeScheduled == nil && !proactiveTurn }
  /// `Admission`'s verdict on `change` in the turn now running (`admissionTurn`), with
  /// `TypedConsent` reading the person's words (`typedWords`). A call while no turn of Brok's own
  /// runs asks: only Brok's own checks make one, with no typed words behind it.
  func admission(_ change: Admission.Change) -> Admission.Verdict {
    guard working else { return .ask }
    return Admission.decide(change, turn: admissionTurn, wordsNameIt: TypedConsent.names(change, in: typedWords))
  }
  /// The site whose Never rule stopped the running scheduled request (BrowserModel.handle):
  /// the run is recorded as blocked, never counted toward the pause.
  var scheduledRuleBlock: String?
  /// A goal check is running: its findings notify through `goalChecked`, so only new ones do.
  var checkingGoal: Bool { activeScheduled?.reminder.goal != nil }
  var autopilot: Bool { standing.levelStands && level.autopilot }
  /// Who is asking, for the approval door: the turn now running, and the level as it is at this
  /// step, so a switch to Every step counts from the next step on.
  var standing: ApprovalDoor.Standing { standing(present: !runsUnattended) }
  /// The same with the caller's own word on whether anybody is there: a task's run can be
  /// unattended while this chat's turn is not.
  func standing(present: Bool) -> ApprovalDoor.Standing {
    // A check-in acts on the person's words alone (`wordsCover`): the level does not stand in it.
    ApprovalDoor.Standing(level: level, levelStands: activeScheduled == nil && !checkingIn, present: present)
  }
  /// Who is asking in one turn's `frame`, at `level` as it is at this step. `present` defaults to
  /// whether anybody is there for that turn.
  nonisolated static func standing(_ frame: TurnFrame, level: ApprovalLevel, present: Bool? = nil) -> ApprovalDoor.Standing {
    ApprovalDoor.Standing(level: level, levelStands: !frame.unattended && !frame.checkingIn, present: present ?? !frame.unattended)
  }
  /// With no chat behind the step, no level stands.
  static func standing(_ relay: RelayOrchestrator?, present: Bool) -> ApprovalDoor.Standing {
    relay?.standing(present: present) ?? .noChat(present: present)
  }
  var level: ApprovalLevel {
    #if DEBUG
    if let autopilotOverride { return autopilotOverride ? .riskyOnly : .everyStep }
    #endif
    // In GateSettings: unset, or a file that cannot be read, is Every step.
    return ApprovalLevel.resolve(stored: GateSettings.shared.object(forKey: Self.autopilotKey))
  }
  /// The user chose a level (the confirmation for Only risky steps and Allow all is the
  /// caller's). Marks the choice as theirs and retires the one-time consent card.
  func setLevel(_ level: ApprovalLevel) {
    objectWillChange.send()
    GateSettings.shared.set(level.storedValue, forKey: Self.autopilotKey)
    Self.setSetting(true, forKey: ApprovalLevel.userSetKey)
    GateSettings.shared.set(false, forKey: ApprovalLevel.defaultedKey)
    finishConsent(proceed: true)
    GuideCenter.shared.record(.approvalChoiceConfirmed)
  }
  /// The engine Brok thinks with: the user's choice, else Brok Native, then any engine that is set
  /// up. Never a local model endpoint on its own: its turns have no Relay tools (`Provider.thinksForBrok`).
  var provider: Provider {
    get {
      if let raw = UserDefaults.standard.string(forKey: Self.providerKey) {
        let chosen = Provider(rawValue: raw)
        if chosen.thinksForBrok, agent.available[chosen] != nil { return chosen }
      }
      return [Provider.brok].first { agent.available[$0] != nil }
        ?? Provider.allCases.first { $0.thinksForBrok && agent.available[$0] != nil } ?? .brok
    }
    set {
      cancelWelcome()
      objectWillChange.send()
      UserDefaults.standard.set(newValue.rawValue, forKey: Self.providerKey)
    }
  }

  static func start(agent: AgentModel, browser: BrowserModel) -> RelayOrchestrator {
    if let shared { return shared }
    let movedFrom = migrate(agent: agent, browser: browser)
    let relay = RelayOrchestrator(agent: agent, browser: browser)
    shared = relay
    // Once, for an install that asked before: it says so, with Undo back to that level.
    if movedFrom != nil { relay.deliver(receipt: ReceiptCopy.allowAll(entry: AllowAllMigration.undoEntry), into: relay.threadID) }
    if persists { Task { await relay.research.load() } }
    // Task panel tabs restored at launch that are Brok's own chats leave it now that Brok
    // knows its chats: they show in the Brok surface.
    TaskDock.shared.dropBrokChats(agent: agent)
    return relay
  }
  private init(agent: AgentModel, browser: BrowserModel) {
    self.agent = agent
    self.browser = browser
    // Library.save writes files only; Relay's folder is private like the rest of the library.
    let folder = browser.library.root.appendingPathComponent("relay", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    chmod(folder.path, 0o700)
    UITreeValues.shared.open(browser.library)
    // A single-assistant library migrates into the first profile, once.
    let profilesDir = folder.appendingPathComponent("relay/profiles/\(RelayTeam.mainID)", isDirectory: true)
    if !FileManager.default.fileExists(atPath: profilesDir.path),
      FileManager.default.fileExists(atPath: folder.appendingPathComponent("relay/state.json").path) {
      try? FileManager.default.createDirectory(at: profilesDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      for name in ["state", "notes", "proposals", "journal", "persona"] {
        let from = folder.appendingPathComponent("relay/\(name).json")
        if FileManager.default.fileExists(atPath: from.path) {
          try? FileManager.default.moveItem(at: from, to: profilesDir.appendingPathComponent("\(name).json"))
        }
      }
    }
    hookRegistry = (try? Data(contentsOf: folder.appendingPathComponent("hooks.json")))
      .flatMap { try? JSONDecoder().decode([RelayHookEntry].self, from: $0) } ?? []
    // Once: the assistant once called "Relay" answers to "Brok". The mark lives in this
    // library's team.json, so a preview's temporary library never marks the real one. A team that
    // decoded is rewritten with the mark. A missing team.json stays missing unless a persona was
    // checked (it can be saved without a team), which saves the marked fresh team so the check
    // runs once. A file that does not decode is left alone and never written (`RelayStateFile`).
    // Every Relay state file below is read the same way, and the person is told once.
    var aside: [String] = []
    let library = browser.library
    let teamFile = browser.library.root.appendingPathComponent("relay/team.json")
    let decodedTeam = Self.read(RelayTeam.self, "relay/team.json", library, &aside)
    let launch = RelayTeam.launching(decodedTeam)
    let loadedTeam = launch.team
    var checkedPersona = false
    if decodedTeam != nil || !FileManager.default.fileExists(atPath: teamFile.path) {
      for id in launch.personas {
        let path = loadedTeam.folder(id) + "/persona.json"
        guard let persona = Self.read(RelayPersona.self, path, library, &aside) else { continue }
        checkedPersona = true
        if let renamed = persona.renamingFormerMain() { try? browser.library.save(renamed, to: path) }
      }
      if launch.rewrite || checkedPersona { try? browser.library.save(loadedTeam, to: "relay/team.json") }
    }
    team = loadedTeam
    // All stored properties must exist before `self` is read, so the profile folder is local here.
    let active = "relay/profiles/\(loadedTeam.activeID)"
    state = Self.read(State.self, active + "/state.json", library, &aside) ?? State()
    // Notes live in the memory store (`openMemory` reads them in); a UI preview, which opens no
    // store, still shows the old file.
    notes = RunMode.previewing ? (library.load([RelayNote].self, from: active + "/notes.json") ?? []) : []
    let loadedTidy = Self.read([RelayNote].self, active + "/proposals.json", library, &aside) ?? []
    tidyProposals = loadedTidy
    proposals = loadedTidy
    let loadedReminders = Self.read([RelayReminder].self, "relay/reminders.json", library, &aside) ?? []
    reminders = loadedReminders
    // Missed runs listed before the last quit come back without a second notification.
    missedRuns = Self.persists
      ? RelayMissedRun.restored(
        Self.read([RelayMissedRun.Saved].self, Self.missedFile, library, &aside) ?? [], reminders: loadedReminders)
      : []
    watches = Self.read([RelayWatch].self, "relay/watches.json", library, &aside) ?? []
    scheduleChanges = Self.read([RelayScheduleChange].self, "relay/schedule-changes.json", library, &aside) ?? []
    journal = Self.read([RelayJournalEntry].self, active + "/journal.json", library, &aside) ?? []
    persona = Self.read(RelayPersona.self, active + "/persona.json", library, &aside) ?? RelayPersona()
    teamJournal = Self.read([RelayJournalEntry].self, "relay/team-journal.json", library, &aside) ?? []
    handoffLedger = Self.read(HandoffLedger.self, Self.handoffsFile, library, &aside) ?? HandoffLedger()
    limitFailovers = Self.read(LimitFailovers.self, Self.limitFailoversFile, library, &aside) ?? LimitFailovers()
    usageTally = Self.read(UsageTally.self, Self.usageTallyFile, library, &aside) ?? UsageTally()
    macAccess = Self.read(MacAccessWait.self, Self.macAccessFile, library, &aside) ?? MacAccessWait()
    activity = Self.read([Activity].self, "relay/activity.json", library, &aside) ?? []
    proactiveMemory = Self.read(RelayProactive.Memory.self, "relay/proactive.json", library, &aside) ?? RelayProactive.Memory()
    chatReadMarks = Self.read([String: String].self, Self.chatReadFile, library, &aside) ?? [:]
    looks = (Self.read(RelayLookStore.self, "relay/look.json", library, &aside) ?? RelayLookStore()).repaired()
    memoryShell = Self.read(MemoryShellState.self, MemoryShellState.path, library, &aside) ?? MemoryShellState()
    // Messages held at the last quit (the 30-minute rule still counts from when each was written).
    // After a relaunch a usage-limit hold always waits for Continue now: its attachments and page
    // were not kept, and whose it was is not either, so it goes as a lower-trust message. One whose
    // chat is gone is dropped.
    let chats = Set(agent.conversations.map(\.id))
    held = (Self.persists ? Self.read([HeldMessage].self, "relay/held.json", library, &aside) : nil)?.compactMap {
      (message: HeldMessage) -> Held? in
      guard message.reason == .usageLimit else { return Held(message: message) }
      guard let chat = message.threadID, chats.contains(chat) else { return nil }
      return Held(message: message, userMessage: false)
    } ?? []
    let previous = agent.hub.onEnd
    agent.hub.onEnd = { [weak self] run in
      previous?(run)
      self?.ended(run)
    }
    // Launched while stopped: whatever comes due before Resume is worded as missed while stopped.
    if state.paused { stoppedSince = .distantPast }
    // Plain reminders handed to macOS at the last quit come back before the clock starts, so
    // nothing fires twice.
    takeBackReminders()
    wakeWatch = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in
        // Only while the clock runs (fixture approvals suspend it).
        guard let self, self.clock != nil else { return }
        self.tick()
        // A usage-limit reset that passed while the Mac slept goes now.
        self.continueAtReset()
      }
    keptAside(aside)
    // Proposals, holds, asks and owned links kept from the last launch (RelayAssistantTools.swift).
    loadAssistantWork()
    // The shared memory and the work ledger open once, off the main thread; no scheduled run
    // starts before the ledger's launch recovery (`openWork`).
    openMemory()
    openWork()
    // An AI app connecting or the network coming back sends what was held (the value is set by
    // the next turn of the run loop: `@Published` sends before it changes).
    // A sign-in made anywhere (a fresh check of the app) counts too.
    heldWatch = agent.$available.map { _ in () }.merge(with: NetworkMonitor.shared.$online.map { _ in () })
      .merge(with: HarnessActions.shared.$needsSignIn.map { _ in () })
      .merge(with: HarnessRegistry.shared.$snapshots.map { _ in () })
      // A hold kept for one chat goes when that chat is on screen again.
      .merge(with: $team.map(\.activeID).removeDuplicates().map { _ in () })
      .receive(on: RunLoop.main)
      .sink { [weak self] in self?.releaseHeld() }
    scheduleHeldTick()
    scheduleUsageTick()
    startClock()
  }
  var knownCache: Set<String>?
  /// The other assistants' current chats, which never show as this one's past chats.
  var otherCurrentCache: Set<String>?
  /// Which try the newest turn in a chat is, of the same words: Try again counts up, and any
  /// other turn starts over at 1 (`TurnActivity.tryWords`).
  @Published var turnTry: (thread: String, number: Int)?
  /// Set while Try again sends: the turn it starts is the same request, sent again (`turn`).
  var tryingAgain = false
  /// Context stays beside its queued message, so removing a message also removes its authority.
  var pendingContext: [(attachments: [BrokAttachment], trail: BrokAttachment?, page: BrokPage?, inWindow: Bool,
                                userMessage: Bool, retried: Bool, request: String?)] = []
  /// The brief's “Waiting on you” section for the turn now running (`RelayPrompt.volatile` puts it
  /// in that turn's context); nil for every other turn. Every turn on Brok's chat sets it.
  var turnBrief: String?
  @Published var briefWaiting: BriefWaiting?
  /// Chats and sites where you said Work here (`CurrentPageContext.workHereKey`), this launch.
  var workHereAllowed: Set<String> = []
  /// Set while a correction stops the turn, so its end starts the next one at once.
  var redirecting = false
  /// Stop came while the turn was still being handed over (`sending`, no run yet).
  var cancelTurn = false
  /// The message turn now running, as it was sent, with the chat it went to (`turn`).
  var turnRequest: (thread: String, held: Held)?
  @Published var connectCards: ConnectCards?
  /// Missing connections met by each chat's running turn, in order, each once (`noteNeed`).
  var turnNeeds: [String: [ConnectNeed]] = [:]
  @Published var activity: [Activity] = []
  var movingCards = false
  var notifiedCards = Set<UUID>()
  /// The card a spoken answer is reaching right now, so its answered line says “by voice”.
  var voiceAnswering: UUID?
  /// The last Automation answer macOS gave for each app (by bundle ID), or a script run told:
  /// macOS cannot say while the app is closed, so the card uses what it last knew, as a hint.
  /// In memory only; nothing known means no Automation line.
  var automationKnown: [String: AutomationState] = [:]
  /// The look Relay wears and the ones before it (RelayLookStore).
  @Published var looks = RelayLookStore()
  #if DEBUG
  /// Checks decide this here, never in the user's defaults.
  var restyleOverride: Bool?
  #endif
  @Published var proactiveMemory = RelayProactive.Memory()
  /// Runs outside Relay that failed or wait for the user: (thread, what happened, the assistant
  /// that raises it).
  var attention: [(thread: String, detail: String, owner: String)] = []
  /// The current turn is one Relay started itself.
  var proactiveTurn = false
  var checkInTurn = false
  /// The last message the person typed in each chat, this launch: a check-in's authority.
  var lastRequest: [String: String] = [:]
  /// Another assistant is speaking first in its own Main chat (`speakFirstElsewhere`): its chat
  /// and id. One turn of one's own at a time, across every assistant.
  var speakingElsewhere: (thread: String, profileID: String)?
  /// Proactive words that wait while the person types in a composer in front (`noticeProactive`).
  var heldNotices: [(thread: String, title: String, body: String)] = []
  /// The loopback receiver, started once hooks are on and Brok is not a preview or check.
  /// A registry change restarts it, so a removed hook stops working at once.
  var hookServer: RelayHookServer?
  /// The registered webhooks: name plus the digest of a secret Brok never keeps whole.
  @Published var hookRegistry: [RelayHookEntry] = []
}

extension BrowserModel {
  /// Relay, when task `id` is Relay's own run, a run it started, or a task one assistant handed
  /// to another (its Autopilot and its panel apply there); nil for every other task.
  func relayTask(_ id: String, _ task: BrowserTask?) -> RelayOrchestrator? {
    guard let relay = RelayOrchestrator.shared else { return nil }
    if task?.allowRelay == true { return relay }
    guard let run = relay.agent.hub.runs.first(where: { $0.taskID == id }) else { return nil }
    return relay.isChild(run.spec.threadID) || run.spec.initiator == .handoff ? relay : nil
  }
  /// Whether nobody is there to answer a card for task `id`: Brok's own scheduled turn is
  /// running it, or a schedule, watch or webhook started this run, while that run is active (Brok's
  /// chat reuses one task across turns, so a finished scheduled turn says nothing about the next).
  /// Every step of such a task is judged as scheduled, and what needs a person (upload,
  /// click_point, page_tool, downloads) is refused before any card.
  func isUnattended(task id: String) -> Bool {
    if let caller = tasks[id]?.caller { return isUnattended(task: caller) }
    if relayTask(id, tasks[id])?.runsUnattended == true { return true }
    return agentTabs.hub?.runs.contains {
      $0.taskID == id && $0.isActive && ($0.spec.initiator?.isUnattended == true || $0.spec.speaksFirstElsewhere)
    } == true
  }
  /// Whether a standing yes (RoutineGrants) may answer a step of task `id`: only in a turn the
  /// person started (`RoutineGrants.standsIn`). Brok's own task counts during the person's own
  /// turn only; a run counts when the person started it, or when Brok started it, and last sent
  /// it work, in the person's own turn (`Child.byPerson`). Never with nobody there.
  func standingYesStands(task id: String) -> Bool {
    guard !isUnattended(task: id) else { return false }
    let relay: RelayOrchestrator? = RelayOrchestrator.shared
    if tasks[id]?.allowRelay == true {
      let turn = threadID(forTask: id).flatMap { relay?.frames[$0] }
      return RoutineGrants.standsIn(relayTurn: turn?.admission ?? .assistant, initiator: nil, fromPersonTurn: false)
    }
    guard let run = agentTabs.hub?.runs.last(where: { $0.taskID == id }) else { return false }
    let fromPerson: Bool = relay?.child(run.spec.threadID)?.byPerson == true
    return RoutineGrants.standsIn(relayTurn: nil, initiator: run.spec.initiator, fromPersonTurn: fromPerson)
  }
  /// Whether task `id` stands at Allow all: one the person asked for, with them there
  /// (`standingYesStands`), when the chosen level is Allow all or the task is one Brok delegated,
  /// which the owner made autonomous (2026-11-16). A plain chat turn at Auto or Manual follows that
  /// level. Never Brok's own task, a paired app's, a hand-off's, or a run nobody attends. A task an
  /// agent called (AppPeerHost) stands as its caller's does.
  func taskStandsProactive(_ id: String) -> Bool {
    if let caller = tasks[id]?.caller { return taskStandsProactive(caller) }
    guard tasks[id]?.allowRelay != true, standingYesStands(task: id) else { return false }
    if RelayOrchestrator.shared?.level == .proactive { return true }
    return agentTabs.hub?.runs.last(where: { $0.taskID == id })?.spec.initiator == .delegated
  }
  /// Who is asking for a step of task `id`: such a task stands at Allow all; every other task
  /// stands as `today` says.
  func standing(task id: String, else today: ApprovalDoor.Standing) -> ApprovalDoor.Standing {
    taskStandsProactive(id) ? .proactiveTask(present: today.present) : today
  }
  /// The thread whose run holds task `id`: a task Brok started, or Brok's own chat.
  func threadID(forTask id: String) -> String? {
    if let run = RelayOrchestrator.shared?.agent.hub.runs.first(where: { $0.taskID == id }) { return run.spec.threadID }
    return tasks[id]?.allowRelay == true ? RelayOrchestrator.shared?.threadID : nil
  }
}

/// Words a proactive turn carries from a chat that read the person's data (a hand-off's task and
/// result, a card's title, a run's error, a goal's findings) into the chat it speaks in: speaks-
/// first context, the huddle, the brief's “Waiting on you” and its goal lines. They go in only
/// once that chat is marked too (`AgentModel.markPersonalRead`), so it loses Brok's computer as
/// the chat they came from did. The first such words mark it; when the mark cannot be saved,
/// every such word is left out.
@MainActor final class PersonalCarry {
  private let agent: AgentModel
  private let thread: String
  private var allowed: Bool?
  init(agent: AgentModel, into thread: String) {
    self.agent = agent
    self.thread = thread
  }
  /// Whether words from a source may go in: always for one that read nothing personal.
  func admits(_ personal: Bool) -> Bool {
    guard personal else { return true }
    if allowed == nil { allowed = agent.markPersonalRead(thread: thread) }
    return allowed == true
  }
}
