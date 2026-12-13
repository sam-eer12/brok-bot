import AppKit
import Foundation
import BrokKit
import BrokHarness

/// What an agent may touch during one run. Shown per run in the at-work popover.
struct RunGrants: Equatable {
  struct Line: Equatable, Hashable {
    var icon: String
    var text: String
    /// Grants that reach the user's own things (sign-ins, files, Mac apps).
    var strong: Bool
  }
  var currentTab = false
  var actions = false
  var edits = false
  var mac = false
  var library = false
  var projectName: String?
  /// Web tabs that hold a sign-in the user makes in them, approved for this run in WebTaskGrant.
  var signIns = false
  /// The agent runs with its own setup (HarnessInstance.ownSetup).
  var ownSetup = false
  var lines: [Line] {
    var out: [Line] = []
    if ownSetup {
      out.append(Line(icon: "person.crop.circle.badge.checkmark", text: "Your own setup: MCP servers, connectors, keys", strong: true))
    }
    if currentTab {
      out.append(Line(icon: "rectangle.on.rectangle", text: "Reads your current tab", strong: true))
    } else if signIns {
      out.append(Line(icon: "person.badge.key", text: "Separate tabs, you can sign in", strong: true))
    } else {
      out.append(Line(icon: "shield", text: "Separate tabs, no sign-ins", strong: false))
    }
    out.append(
      actions
        ? Line(icon: "cursorarrow.click", text: "Can click and type on sites", strong: true)
        : Line(icon: "eye", text: "Read-only on sites", strong: false))
    if let projectName {
      out.append(
        edits
          ? Line(icon: "pencil", text: "Can edit files in \(projectName)", strong: true)
          : Line(icon: "doc.text.magnifyingglass", text: "Reads \(projectName)", strong: false))
    }
    if library { out.append(Line(icon: "books.vertical", text: "Reads your library", strong: false)) }
    if mac {
      out.append(Line(icon: "macwindow", text: "Mac apps, scripts shown first", strong: true))
    }
    return out
  }
}

/// Everything fixed when a run starts.
struct RunSpec {
  var threadID: String
  var provider: Provider
  var executable: String
  var model: String
  var effort: String
  var mode: TaskMode
  var projectID: String?
  var projectName: String?
  var title: String
  var scope: String
  var autoRouting: Bool
  var grants: RunGrants
  var limits: RunLimits
  var permission: RunPermissionMode = .supervised
  /// Relay's own run (RelayOrchestrator): it holds Relay's tools and takes none of the task slots.
  var relay = false
  /// What set this run in motion (the agent-history ledger records it); nil when the user did.
  var initiator: AgentHistoryRun.Initiator?
  /// Another assistant speaking first in its own chat (RelayOrchestrator.speakFirstElsewhere, the only non-Relay run Brok starts as itself): nobody asked for it, so it is unattended for downloads, uploads, clicks and backup moves.
  var speaksFirstElsewhere: Bool { initiator == .relay && !relay }
}

extension TaskMode {
  /// Stable key stored in `sessions/runs.jsonl`.
  var runKey: String {
    switch self {
    case .auto: return "auto"
    case .answer: return "answer"
    case .library: return "library"
    case .anywhere: return "anywhere"
    case .research: return "research"
    case .page: return "page"
    case .project: return "project"
    }
  }
}

/// One CLI process with its own browser capability, transcript and status.
@MainActor final class AgentRun: ObservableObject, Identifiable {
  private(set) var spec: RunSpec
  /// Process grants and session choices remain fixed even if next-turn switches change.
  let initialSpec: RunSpec
  var startTicket: AgentStartTicket?
  var startupTask: Task<Void, Never>?
  var pendingHistoryGrants: [(AgentHistoryEvent.Grant, Bool, AgentHistoryEvent.Effect)] = []
  /// The browser capability task. Revoked when this run ends, and only this run.
  let taskID: String
  @Published var record: RunRecord
  @Published var phase = "Starting"
  @Published var transcript: [AgentMessage] {
    didSet { transcriptRevision &+= 1 }
  }
  /// Lets the selected-thread mirror ignore events that changed only run metadata.
  private(set) var transcriptRevision: UInt64 = 0
  @Published var error: String?
  @Published var summary: TurnSummary?
  /// Tool steps read from the CLI's own events (files, commands, searches). Browser steps live on
  /// the agent tab board. Shown as the task panel's step timeline.
  @Published var steps: [AgentStep] = []
  // Host replies stay out of the published transcript and are released when the run ends.
  var checkpointResults: [TaskCheckpoint.Step] = []
  func recordToolResult(_ step: AgentStep, shown: [String: Any]) {
    guard isActive, shown["type"] as? String != "image" else { return }
    let failed = shown["ok"] as? Bool == false || (shown["error"] != nil && !(shown["error"] is NSNull))
    // The tool host already sanitized the result. Avoid another full scan of a large page
    // here. The cache redacts the bounded excerpt again before writing it to disk.
    let result = failed ? "" : (shown["result_untrusted"] as? String ?? BrowserModel.journalText(shown))
    let excerpt = AgentPrivacy.clipped(result, limit: TaskCheckpointCache.maxToolOutputChars)
    checkpointResults.append(TaskCheckpoint.Step(
      id: step.id, tool: step.tool, label: AgentPrivacy.redact(step.label, limit: 240), failed: failed,
      error: failed ? "Tool returned an error" : nil, output: failed ? nil : excerpt))
    if checkpointResults.count > TaskCheckpointCache.maxSteps { checkpointResults.removeFirst() }
  }
  var behaviorContext: AgentHistoryRun?
  weak var behaviorBrowser: BrowserModel?
  var behaviorOperations: [String: UUID] = [:]
  var behaviorFailedOperations = Set<UUID>()
  var behaviorApprovals = Set<String>()
  var behaviorSession: String?
  /// What the agent is doing this second, for the task panel's Now line.
  @Published var now: String?
  /// The model's reasoning as it streams (Codex summaries, Claude thinking). Not persisted.
  var thinking = "" {
    didSet {
      StreamRenderScheduler.shared.schedule(self) { [weak self] in self?.objectWillChange.send() }
    }
  }
  /// Codex's user-facing updates, kept separate from reasoning and the copyable answer.
  @Published var commentary = ""
  /// What the last model request carried, cached part included: the size of the session the
  /// thread resumes. Large sessions answer slowly or not at all (ThreadSessionNote).
  @Published var contextTokens: Int?
  /// The model's context window as the harness printed it (Codex's app server, Claude Code's
  /// `result`); nil when it printed none.
  var contextWindow: Int?
  /// How much of that window the task has used, for its result line: the harness's own counts,
  /// else an estimate from the transcript against the model's known window; nil when neither.
  var contextMeter: ContextMeter? {
    ContextMeter.measure(
      reported: contextTokens, window: contextWindow, estimate: ChatCondense.estimate(transcript),
      knownWindow: ContextMeter.knownWindow(spec.provider.driver, model: spec.model))
  }
  /// This run's end condensed the thread (ChatCondense), so the next turn starts fresh and
  /// `contextTokens` no longer describes what it resends; Undo clears it.
  @Published var folded = false
  var nowAt: Date?
  var remoteID: String?
  /// This run's private picture folder, deleted when the run ends.
  var attachments: URL?
  /// The documents staged in `attachments`, with their digests: what `upload` may send.
  var documents: [PageContext.Document] = []
  /// A redacted journal copy for Library mode; original records are never its working directory.
  var libraryContext: URL?
  var runtimeDirectory: URL?
  /// The outcome and summary the agent reported with its `finish` call. They take priority
  /// over the exit code and the classifier when the run completes.
  var reportedOutcome: RunRecord.Outcome?
  var reportedSummary: String?
  /// The tool count at the last step-budget refill (StopNote stepLimit: tell x2).
  var stepRefill = 0
  /// The hub's clocks restart here after a limit cut that carried on (R4, R34).
  var limitStart: Date?
  /// The site whose verification check the run stopped at: the person finishes it, then hands back.
  var verification: String?
  /// The engine was started for this turn (`AgentHub.launch`). A start refused before that, by its
  /// history or access checks, is not the engine failing.
  var launched = false
  /// The watchdog ended the turn at its kind's time limit: the task ran long, the engine did not fail.
  var overLimit = false
  /// The step budget this turn ran out of (StepBudget): it stopped as Stop stops a turn.
  var stepLimit: Int?
  /// The engine itself failed this turn: it was started, then reported an error, exited non-zero,
  /// stalled or refused the model (HarnessRegistry.noteModelRejection). A Stop, a time limit, a
  /// turn waiting on the person, a model declining the request (ACPMessages.refusal) and a start
  /// refused before launch are not; only this moves a chat to a backup (AgentModel.fallBack).
  var engineFailed: Bool {
    guard launched, !overLimit, let error, error != ACPMessages.refusal else { return false }
    return record.outcome == .stuck
  }
  /// The AI app said its usage limit stopped this turn, with its reset time when it named one
  /// (UsageLimit, from its own stream event or error text). Kept only on a failed turn (finish);
  /// Brok's chat holds such a turn instead of failing it (RelayOrchestrator.holdLimited).
  var usageLimit: UsageLimit?
  /// The provider's own count of the share it has left after this turn (an API route's rate-limit
  /// headers); read once by `RelayOrchestrator.tallyUsage`.
  var usageLeft: Double?
  /// The context tokens an engine's own ACP `usage_update` counted (never an estimate); read once
  /// by `RelayOrchestrator.tallyUsage` when the turn reported no usage of its own.
  var reportedContext: Int?
  /// This failed turn's message went on to another AI app (RelayOrchestrator.moveOnAfterFailure):
  /// its held row says so, so the chat shows no failure line for it.
  var movedOn = false
  /// The AI app's own error said it is signed out (`HarnessParse.asksSignIn`). Set by finish on
  /// a failed turn only; Brok's chat then asks for the sign-in (ConnectNeed.aiApp) and keeps the
  /// person's message to send once after it.
  var signedOut = false
  /// finish reached the browser; the run ends shortly after (AgentHub.endAtFinish).
  var finishCalled = false
  /// The folder the CLI runs in.
  var folder: URL?
  /// Actions the CLI refused because the user has not allowed them (edits in a read-only turn).
  var approvals: [PendingApproval] = []
  var harnessTurn: HarnessTurn?
  /// The turn Engines runs, for a CLI that has a driver; nil on the other launch paths.
  var engineRequest: TurnRequest?
  var engineTurn: EngineTurn? { harnessTurn as? EngineTurn }
  /// For an engine run: nil once Engines took the turn, else why the run ended before that.
  private(set) var startResult: String??
  private var startWaiters: [(String?) -> Void] = []
  func resolveStart(_ result: String?) {
    guard startResult == nil else { return }
    startResult = .some(result)
    for waiter in startWaiters { waiter(result) }
    startWaiters = []
  }
  func waitForStart() async -> String? {
    if let startResult { return startResult }
    return await withCheckedContinuation { continuation in startWaiters.append { continuation.resume(returning: $0) } }
  }
  /// Words the person sent into this turn that its engine has not read yet (`AgentHub.steer`).
  @Published var steering = SteerLedger()
  /// Takes back words the engine never read: their owner keeps them for the next turn.
  var unread: (@MainActor ([String]) -> Void)?
  /// The engine read the person's words: their bubble joins the transcript. Mid-answer it goes
  /// just above the reply that is streaming, so the reply stays the last assistant message;
  /// after an answer it goes below it, with a new empty reply.
  func took(_ text: String, ownReply: Bool) {
    let own: Bool? = initialSpec.grants.ownSetup ? true : nil
    let person = AgentMessage(role: "you", text: text, own: own)
    if !ownReply, let last = transcript.indices.last, transcript[last].role == "assistant" {
      transcript.insert(person, at: last)
    } else {
      transcript += [person, AgentMessage(role: "assistant", text: "", own: own)]
    }
  }
  /// Characters of the prompt Brok handed the CLI, set once it launched; nil for a run that
  /// never started. The turn's usage estimate when the CLI reports no tokens (RouteUsage).
  var promptCharacters: Int?
  /// Set by a warm thread before the turn completes: the capability and runtime folder stay
  /// alive with the retained process, and the thread ends them when it closes.
  var keepsTask = false
  nonisolated let id: String
  var isActive: Bool { record.outcome == .running }
  /// Only this turn can explain its outcome; an earlier answer must never fill a failed reply.
  var currentTurnResponse: String? {
    guard let input = transcript.lastIndex(where: { $0.role == "you" || $0.role == "user" }) else { return nil }
    return transcript.suffix(from: input + 1).last(where: {
      $0.role == "assistant" && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    })?.text
  }
  var attentionDetail: String? {
    RunAttention.detail(outcome: record.outcome, error: error,
      question: approvals.isEmpty ? summary?.question : ApprovalEvents.summary(approvals.count),
      reported: reportedSummary, saved: record.attentionDetail, summary: record.summary,
      // Progress text cannot establish why a task failed. An input request may use its reply.
      response: record.outcome == .waiting ? currentTurnResponse : nil)
  }
  init(spec: RunSpec, taskID: String, transcript: [AgentMessage]) {
    self.spec = spec
    initialSpec = spec
    self.taskID = taskID
    self.transcript = transcript
    let record = RunRecord(
      threadID: spec.threadID, provider: spec.provider.rawValue, model: spec.model,
      effort: spec.effort, mode: spec.mode.runKey, projectID: spec.projectID,
      projectName: spec.projectName, title: spec.title)
    self.record = record
    id = record.id
  }
  var outcomeText: String {
    switch record.outcome {
    case .running: return phase
    case .done: return "Done"
    case .waiting:
      return !approvals.isEmpty ? "Needs your approval"
        : verification.map { "Needs you: verification check on \($0)" } ?? "Needs you"
    case .stuck: return "Could not finish"
    case .stopped: return "Stopped"
    }
  }
  /// Records one activity: the Now line always, the timeline unless the board already has it.
  func track(_ activity: RunActivity?, id: String? = nil) {
    guard let activity else { return }
    reportBehaviorTool(activity, id: id)
    now = activity.now
    nowAt = Date()
    guard !activity.browser else { return }
    if let id, steps.contains(where: { $0.id == id }) { return }
    var step = AgentStep(tool: activity.tool, label: activity.done)
    if let id { step.id = id }
    steps.append(step)
    if steps.count > AgentTabPolicy.maxSteps { steps.removeFirst() }
    if transcript.last?.role != "assistant" {
      transcript.append(AgentMessage(role: "assistant", text: "", own: initialSpec.grants.ownSetup ? true : nil))
    }
    let index = transcript.count - 1
    var actions = transcript[index].activities ?? []
    TranscriptActivity.merge([TranscriptActivity(id: step.id, tool: activity.tool, label: activity.done)], into: &actions)
    transcript[index].activities = actions
    if let name = ReplySources.readName(tool: activity.tool, done: activity.done) { noteRead(name) }
  }
  /// A page or file this turn read, by its host or file name only: the reply's source line under a
  /// chart or diagram (ReplySources). Never page text.
  func noteRead(_ name: String) {
    if transcript.last?.role != "assistant" {
      transcript.append(AgentMessage(role: "assistant", text: "", own: initialSpec.grants.ownSetup ? true : nil))
    }
    let i = transcript.count - 1
    var read = transcript[i].read ?? ReplySources()
    read.add(name)
    if transcript[i].read != read { transcript[i].read = read }
  }
  /// Marks a timeline step failed (a command that exited with an error).
  func failStep(_ id: String, _ message: String) {
    if let operation = behaviorOperations[id], behaviorFailedOperations.insert(operation).inserted {
      recordBehavior(.toolFailureReported, source: .harness, operationID: operation)
    }
    guard let i = steps.lastIndex(where: { $0.id == id }), steps[i].failed == nil else { return }
    steps[i].failed = message
    for index in transcript.indices {
      if let action = transcript[index].activities?.firstIndex(where: { $0.id == id }) {
        transcript[index].activities?[action].failed = true
      }
    }
  }
  /// A main-agent Claude message started; the split waits for its first text, so a last message
  /// with no text (after `finish`) leaves the answer in place. OpenCode's split waits the same way.
  var messageStarted = false
  /// A new main-agent message: the text said before it was narration between tool calls.
  /// It moves to the commentary, as Codex's does, and the answer starts again, so the reply is the
  /// last message only and not every progress line run together ("…then I'll submit.All fields set.").
  func startNewMessage() {
    guard let i = transcript.indices.last, transcript[i].role == "assistant", !transcript[i].text.isEmpty
    else { return }
    commentary += (commentary.isEmpty ? "" : "\n\n") + transcript[i].text
    transcript[i].text = ""
  }
  /// A screenshot the agent took: it joins the turn's answer (AgentMessage.images), which text
  /// updates never touch, so it stays when the text moves to the commentary.
  func addPicture(_ path: String) {
    if transcript.last?.role != "assistant" {
      transcript.append(AgentMessage(role: "assistant", text: "", own: initialSpec.grants.ownSetup ? true : nil))
    }
    let i = transcript.count - 1
    transcript[i].images = (transcript[i].images ?? []) + [path]
  }
  /// A browser-socket step that was refused, declined or failed: the turn's reply carries it as a
  /// failed activity, so the chat shows it and a condensed chat keeps that reply verbatim.
  func failBrowserStep(_ reason: String) {
    if transcript.last?.role != "assistant" {
      transcript.append(AgentMessage(role: "assistant", text: "", own: initialSpec.grants.ownSetup ? true : nil))
    }
    let i = transcript.count - 1
    var actions = transcript[i].activities ?? []
    TranscriptActivity.merge([TranscriptActivity(id: "refused-" + UUID().uuidString, tool: "browser", label: "Not done: " + reason, failed: true)], into: &actions)
    transcript[i].activities = actions
  }
  /// A card this run's task put to the person, with the answer, as a step of the turn's reply, so
  /// the task's record (and its session log) keeps it where it happened. Anything but a yes counts
  /// as a step not done, which a condensed chat keeps verbatim.
  func noteCard(_ title: String, _ answer: ApprovalGate.HumanAnswer) {
    if transcript.last?.role != "assistant" {
      transcript.append(AgentMessage(role: "assistant", text: "", own: initialSpec.grants.ownSetup ? true : nil))
    }
    let i = transcript.count - 1
    var actions = transcript[i].activities ?? []
    TranscriptActivity.merge([TranscriptActivity(id: "card-" + UUID().uuidString, tool: SessionLog.cardTool,
                                                 label: SessionLog.cardLabel(title, answer), failed: answer != .yes)],
                             into: &actions)
    transcript[i].activities = actions
  }
  /// The tool name of a choice Brok made on a page by itself; the chat shows these as chips.
  nonisolated static let choiceTool = "choice"
  /// A choice Brok made on the page by itself (a consent overlay's most private option): the
  /// turn's reply carries it, and the chat shows it as a chip (ThreadMessageContent).
  func noteBrowserChoice(_ line: String) {
    if transcript.last?.role != "assistant" {
      transcript.append(AgentMessage(role: "assistant", text: "", own: initialSpec.grants.ownSetup ? true : nil))
    }
    let i = transcript.count - 1
    var actions = transcript[i].activities ?? []
    TranscriptActivity.merge([TranscriptActivity(id: "choice-" + UUID().uuidString, tool: Self.choiceTool, label: line)], into: &actions)
    transcript[i].activities = actions
  }
  func append(_ text: String) {
    guard let i = transcript.indices.last, transcript[i].role == "assistant" else { return }
    if transcript[i].text.utf8.count < 100_000 || transcript[i].text.count < 100_000 {
      transcript[i].text += text
    }
  }
  /// A grant switched from the task panel while the run works. Click & type and Mac actions
  /// take effect at once: the browser's tool gate checks them per call. Sign-ins and project
  /// edits are fixed for the running process (its data store, the CLI's flags), so they
  /// take effect from the next step the user sends; the run's record shows the new choice.
  func setGrant(_ kind: TaskPermissions.Kind, _ on: Bool, browser: BrowserModel, agent: AgentModel?) {
    objectWillChange.send()
    switch kind {
    case .act:
      spec.grants.actions = on
      browser.tasks[taskID]?.allowActions = on
      // The composer's choice too, so the next step in the thread runs with it. The saved default
      // stays with Task options.
      composer(agent)?.allowActions = on
    case .mac:
      spec.grants.mac = on
      browser.tasks[taskID]?.allowMac = on
      composer(agent)?.allowMacActions = on
    case .edits:
      spec.grants.edits = on
      composer(agent)?.allowProjectEdits = on
      AgentModel.remember(.edits, on)
    case .signIns:
      spec.grants.signIns = on
      if on { WebTaskGrant.shared.grant(thread: spec.threadID) } else { WebTaskGrant.shared.revoke(thread: spec.threadID) }
    case .pages: break
    }
    let grant: AgentHistoryEvent.Grant?
    switch kind {
    case .act: grant = .actions
    case .mac: grant = .mac
    case .edits: grant = .edits
    case .signIns: grant = .signIns
    case .pages: grant = nil
    }
    if let grant {
      recordBehavior(.grantChanged, grant: grant, enabled: on,
                     effect: [.edits, .signIns].contains(grant) ? .nextTurn : .currentRun)
    }
  }
  /// A finished task's switch sets what the next step in this thread may do: the composer's choice
  /// and the thread's sign-in approval. The task's own record keeps the access it ran with.
  func setNextGrant(_ kind: TaskPermissions.Kind, _ on: Bool, agent: AgentModel?) {
    guard canSetNext(kind, agent: agent) else { return }
    objectWillChange.send()
    switch kind {
    case .act: composer(agent)?.allowActions = on
    case .mac: composer(agent)?.allowMacActions = on
    case .edits: composer(agent)?.allowProjectEdits = on
    case .signIns:
      if on { WebTaskGrant.shared.grant(thread: spec.threadID) } else { WebTaskGrant.shared.revoke(thread: spec.threadID) }
    case .pages: break
    }
  }
  /// Whether a finished task's switch for `kind` can act. The composer holds the open thread's
  /// choices only (opening another thread resets them), so Click & type, Mac actions and project
  /// edits switch only while this task's thread is open. Anywhere mode always allows Mac actions,
  /// so that switch is hidden there, as in Task options. Project edits switch only when the next
  /// step works in a project.
  func canSetNext(_ kind: TaskPermissions.Kind, agent: AgentModel?) -> Bool {
    switch kind {
    case .signIns: return true
    case .pages: return false
    case .mac: return composer(agent).map { $0.mode != .anywhere } ?? false
    case .act: return composer(agent) != nil
    case .edits: return composer(agent).map { $0.mode == .project && $0.projectID != nil } ?? false
    }
  }
  /// Whether the task panel shows a switch for `kind`. Read pages has none: every task reads pages.
  /// A running task's Project edits has none when the task works outside a project.
  func canSwitch(_ kind: TaskPermissions.Kind, agent: AgentModel?) -> Bool {
    guard kind != .pages else { return false }
    guard isActive else { return canSetNext(kind, agent: agent) }
    return kind != .edits || spec.grants.projectName != nil
  }
  /// Whether this task's thread is the one open in the composer.
  func threadIsOpen(agent: AgentModel?) -> Bool { composer(agent) != nil }
  /// What the panel's switch for `kind` reads: the run's access while it works, the next step's
  /// access after it ends.
  func switchValue(_ kind: TaskPermissions.Kind, agent: AgentModel?) -> Bool {
    isActive ? grant(kind) : nextGrant(kind, agent: agent)
  }
  /// What the run itself had for `kind`. A switch during the run changes `spec.grants` at once,
  /// but sign-ins and project edits hold only from the next step, so for those two the run's
  /// history record (its grants at start) is the truth.
  func ranWith(_ kind: TaskPermissions.Kind) -> Bool {
    switch kind {
    case .signIns: return behaviorContext?.grants.signIns ?? grant(kind)
    case .edits: return behaviorContext?.grants.edits ?? grant(kind)
    case .pages, .act, .mac: return grant(kind)
    }
  }
  /// The panel's switch for `kind` changed.
  func setSwitch(_ kind: TaskPermissions.Kind, _ on: Bool, browser: BrowserModel, agent: AgentModel?) {
    if isActive { setGrant(kind, on, browser: browser, agent: agent) } else { setNextGrant(kind, on, agent: agent) }
  }
  /// The composer when this task's thread is the one open in it.
  private func composer(_ agent: AgentModel?) -> AgentModel? {
    agent?.conversationID == spec.threadID ? agent : nil
  }
  /// What a finished task's switch reads: the next step's access.
  func nextGrant(_ kind: TaskPermissions.Kind, agent: AgentModel?) -> Bool {
    switch kind {
    case .act: return composer(agent)?.allowActions ?? false
    case .mac: return composer(agent)?.allowMacActions ?? false
    case .edits: return composer(agent)?.allowProjectEdits ?? false
    case .signIns: return WebTaskGrant.shared.isGranted(thread: spec.threadID)
    case .pages: return true
    }
  }
  /// What the panel's switch for `kind` reads.
  func grant(_ kind: TaskPermissions.Kind) -> Bool {
    switch kind {
    case .act: return spec.grants.actions
    case .mac: return spec.grants.mac
    case .edits: return spec.grants.edits
    case .signIns: return spec.grants.signIns
    case .pages: return true
    }
  }
  /// Reasoning is bounded like the transcript: once full, the oldest part gives way.
  func think(_ text: String) {
    guard !text.isEmpty else { return }
    if text == "\n\n", thinking.isEmpty || thinking.hasSuffix("\n\n") { return }
    thinking += text
    if thinking.utf8.count > 100_000 && thinking.count > 100_000 {
      thinking = String(thinking.suffix(80_000))
    }
  }
}
