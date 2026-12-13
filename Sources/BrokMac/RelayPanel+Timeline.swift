import AVFoundation
import AppKit
import Combine
import BrokKit
import Speech
import SwiftUI
import UniformTypeIdentifiers

// The panel's message list: its layout, the live turn's transcript, the turn lines Brok writes
// itself, a sent message's arrival, and the list (`RelayMessages`).
/// Where things go in a message list (`RelayMessages`): the messages shown, the message that
/// started the newest turn, the task cards above them and their order, the newest run of replies
/// and the newest brief's message.
private struct RelayMessageLayout {
  /// The messages this layout reads: those it draws, with a few before them for context.
  let shown: [AgentMessage]
  /// Where `shown` starts in the whole conversation.
  var offset = 0
  /// Every message in the conversation, for what only the newest message has.
  var count = 0
  /// Older messages drawn outside the chat's own layout (`EarlierPages`): no newest turn's
  /// lines, status or cards there.
  var older = false
  let turnStart: Int?
  /// The message the work trail sits under: the one before the turn's first reply, or the last
  /// while no reply has come. The same message either way, so the trail keeps its place (and
  /// the fold the person chose) when the first reply lands. Nil, with no turn shown, puts it last.
  let trailAfter: Int?
  let above: [String]
  let order: [String]
  let briefAsk: String?
  /// The messages the room between turns goes above (`ChatTurns.breaks`).
  let turnBreaks: Set<String>
}

/// What an older message of Brok's chat draws from (`RelayMessages.olderRow`).
private struct RelayOlderKey: Equatable {
  let near: [AgentMessage]
  let editing: Bool
  let editable: Bool
  /// Undo on a condensed divider, which a turn's end makes available.
  let undoable: Bool
  let unread: Bool
  let face: String?
  let speaker: String?
  /// No later message has receipts: this one's are the newest, and only those show Undo.
  let newestReceipt: Bool
}

/// One reply, worked out once for its parts: its message and place, whether it starts or ends a
/// run, whether it is the newest message, its shown words and chips, and whether its receipts are
/// the newest (only those show Undo).
private struct RelayReplyFacts {
  let message: AgentMessage
  let index: Int
  let first: Bool
  let last: Bool
  let newest: Bool
  let text: String
  let chips: [String]
  let newestReceipt: Bool
  /// The ideas in a reply to Brok's own check-in or brief (`RelayMessages.ideas`); none otherwise.
  let ideas: [RelayProactive.Idea]
  /// What started the turn when Brok spoke first and the chat draws no line for it
  /// (`RelayAutomatic.showsLine`): the reply's ⋯ menu then leads to where it is turned off.
  let spokeFirst: RelayAutomatic.Kind?
}

/// What every message list in one chat shares: its task cards, the brief's Go to card, the open
/// approval cards, Edit and rerun, the chat's own assistant and every assistant.
struct RelayChatShared {
  let cards: [RelayTaskCardSlot]
  let goToCard: (UUID) -> Void
  let openCards: Set<UUID>
  let edit: ((String, String) -> String?)?
  let face: RelayProfile?
  let profiles: [RelayProfile]
}

struct RelayTranscript: View {
  @ObservedObject var run: AgentRun
  let answered: [RelayOrchestrator.AnsweredApproval]
  let p: Palette
  var floating = false
  var cards: [RelayTaskCardSlot] = []
  var card: ((String, Bool) -> AnyView)? = nil
  var brief: RelayOrchestrator.BriefWaiting? = nil
  var goToCard: ((UUID) -> Void)? = nil
  var openCards: Set<UUID> = []
  var edit: ((String, String) -> String?)? = nil
  var handoffTargets: [(id: String, name: String)] = []
  var handOff: ((String, String) -> Void)? = nil
  var speaker: RelayProfile? = nil
  var face: RelayProfile? = nil
  var profiles: [RelayProfile] = []
  var relay: RelayOrchestrator? = nil
  /// The title of a card that waits for the person in this chat: the plan's step asks first.
  var asking: String? = nil
  /// The person's next words, from the press of Send until their run exists: they follow the
  /// ended turn's messages, with a bare trail.
  var outgoing: RelayOrchestrator.Outgoing? = nil
  /// A card or a question waits on the person: the trail stands still.
  var waiting = false
  /// Undo on a condensed divider, quick-reply chips, Try again and Read aloud: an ended turn's only.
  var undoCondense: ((String) -> Void)? = nil
  var chipSend: ((String) -> Void)? = nil
  var retry: (() -> Void)? = nil
  /// Try again on the failed line of a turn that ended with a cause; nil when the words were not the person's.
  var again: (() -> Void)? = nil
  var speak: ((String) -> Void)? = nil
  var body: some View {
    let live: Bool = run.isActive
    let next: RelayOrchestrator.Outgoing? = live ? nil : outgoing
    RelayMessages(messages: run.transcript + (next?.messages ?? []), working: live || next != nil, phase: live ? run.phase : nil,
                  p: p, answered: answered, floating: floating,
                  cards: cards, card: card, brief: brief, goToCard: goToCard, openCards: openCards,
                  undoCondense: undoCondense, edit: edit,
                  handoffTargets: handoffTargets, handOff: handOff, speaker: speaker,
                  face: face, profiles: profiles, relay: relay, trail: trail(next),
                  chipSend: chipSend, retry: retry, speak: speak)
      // VoiceOver hears the turn start and end, once each: the trail has no typing row to say it.
      .onChange(of: run.id + (live ? ":live" : ":ended"), initial: true) {
        let name: String = speaker?.name ?? face?.name ?? "Brok"
        if live { ChatAnnouncement.turnBegan(name, key: run.id) } else { ChatAnnouncement.turnEnded(name, how: ended, key: run.id) }
      }
    // A turn that failed says so in place, with what went wrong behind Details. Signed out and a
    // usage limit have their own cards, and a message that moved on to another AI app its held row.
    if !live, next == nil, run.record.outcome == .stuck, !run.signedOut, run.usageLimit == nil, !run.movedOn {
      TurnFailureLine(words: TurnFailure.couldNotAnswer(speaker?.name ?? face?.name ?? "Brok", reason: run.error,
                                                        app: run.spec.provider.name),
                      cause: run.error.map { AgentPrivacy.redact($0) },
                      attempt: relay?.tryNumber(in: run.spec.threadID) ?? 1, retry: again, retryTitle: "Try again")
    }
    // What the turn has to show while it runs: asks, lines, answers, receipts and its plan card.
    if live, let relay {
      LiveTurnFacts(desk: relay.desk, chat: run.spec.threadID, relay: relay, profiles: profiles,
                    now: run.now, gateAsked: asking != nil)
    }
  }
  /// How the turn ended, after the assistant's name, for VoiceOver.
  var ended: String {
    switch run.record.outcome {
    case .done, .running: return "finished"
    case .stopped: return "stopped"
    case .stuck: return "could not finish"
    case .waiting: return "needs you"
    }
  }
  /// The newest turn's work: a bare trail under words still on their way, else this run's.
  private func trail(_ next: RelayOrchestrator.Outgoing?) -> AnyView? {
    if let next {
      let stop: (() -> Void)? = relay.map { relay in { relay.stopReply() } }
      return AnyView(ThinkingTrail(steps: [], startedAt: next.at, attempt: relay?.tryNumber(in: run.spec.threadID) ?? 1,
                                   stop: stop))
    }
    guard let relay else { return nil }
    // A message written after this run began (one kept because it could not be sent) is not the
    // run's turn: no trail under it.
    let asked: Date? = run.transcript.last(where: { $0.role == "you" })?.sentAt
    if !run.isActive, let asked, asked > run.record.startedAt { return nil }
    let pressed: Date? = relay.sendPressed.flatMap { pressed in
      run.transcript.contains { $0.id == pressed.message } ? pressed.at : nil
    }
    // Stop on the quiet line only for a reply this chat may stop (`replyingHere`).
    let stop: (() -> Void)? = run.isActive && relay.replyingHere ? { relay.stopReply() } : nil
    return AnyView(RunTrail(run: run, browser: relay.browser, since: pressed, waiting: waiting,
                            attempt: relay.tryNumber(in: run.spec.threadID), stop: stop,
                            retry: { _ = relay.ask($0, interrupt: false) }))
  }
}

/// A chat spaced by turn: a turn (the person's message and everything Brok shows for it) sits
/// `AssistantMetrics.turnInnerGap` apart, and `turnGap` goes above the first thing each later turn
/// draws. Mirrors `RelayMessages.messageBody`, so a turn that draws nothing leaves no hole.
enum ChatTurns {
  /// The ids of the messages the turn gap goes above. Never the first thing drawn.
  static func breaks(_ shown: [AgentMessage]) -> Set<String> {
    var breaks: Set<String> = []
    var pending = false
    var drawnBefore = false
    for index in shown.indices {
      if starts(index, in: shown) { pending = true }
      guard draws(index, in: shown) else { continue }
      if pending && drawnBefore { breaks.insert(shown[index].id) }
      pending = false
      drawnBefore = true
    }
    return breaks
  }
  /// A turn starts at the person's message (a run of their messages is one turn, as `messageBody`
  /// joins them), at a turn Brok started itself, and at a condensed divider.
  static func starts(_ index: Int, in shown: [AgentMessage]) -> Bool {
    let message: AgentMessage = shown[index]
    if message.condensed != nil { return true }
    guard message.role == "you" else { return false }
    if index == 0 || RelayAutomatic.kind(of: message.text) != nil { return true }
    let before: AgentMessage = shown[index - 1]
    return !(before.role == "you" && RelayAutomatic.kind(of: before.text) == nil && before.attached == nil)
  }
  /// Whether `messageBody` draws anything for the message.
  static func draws(_ index: Int, in shown: [AgentMessage]) -> Bool {
    let message: AgentMessage = shown[index]
    if message.condensed != nil { return true }
    if let line = message.line, !line.isEmpty { return true }
    if message.role == "you", let automatic = RelayAutomatic.kind(of: message.text) {
      // Brok speaking first has no line: its reply is the first thing the turn draws.
      guard RelayAutomatic.showsLine(automatic) else { return false }
      let next: AgentMessage? = index + 1 < shown.count ? shown[index + 1] : nil
      return !(next.map { $0.role == "assistant" && RelayAutomatic.isQuiet(reply: $0.text) } ?? false)
    }
    if message.role == "assistant", RelayAutomatic.hidesReply(message, after: shown[..<index]) { return false }
    return message.role == "you" || RelayMessages.drawsReply(message)
  }
}

extension RelayMessages {
  /// The ideas in a reply to Brok's own check-in or brief; none for any other reply.
  static func ideas(_ message: AgentMessage, after earlier: ArraySlice<AgentMessage>) -> [RelayProactive.Idea] {
    guard message.text.contains(RelayProactive.ideaMark),
      let asked = earlier.last(where: { $0.role != "assistant" }),
      [.checkIn, .brief].contains(RelayAutomatic.kind(of: asked.text))
    else { return [] }
    return RelayProactive.ideas(in: message.text)
  }
}

extension RelayAutomatic {
  /// A reply with nothing to show: a check-in's “nothing” anywhere, and NOTHING NEW where it
  /// answers a turn Brok started itself (a schedule, a goal, an alert). The current chat, a past
  /// chat and Export… all hide it.
  static func hidesReply(_ message: AgentMessage, after earlier: ArraySlice<AgentMessage>) -> Bool {
    if RelayProactive.isNothing(message.text) { return true }
    guard isQuiet(reply: message.text), let asked = earlier.last(where: { $0.role != "assistant" }) else { return false }
    return kind(of: asked.text) != nil
  }
}

/// Where a turn nobody typed began, in Brok's chat and a past chat (RelayAutomatic): the mark,
/// what started it and an info glyph, never the prompt. A click says why the person is seeing it,
/// with the way to Settings › Brok, where that schedule or alert changes. A check-in and the
/// brief have no line (`RelayAutomatic.showsLine`): they read as Brok's next message.
struct AutomaticTurnLine: View {
  let prompt: String
  let kind: RelayAutomatic.Kind
  @State private var showsWhy = false
  @Environment(\.palette) var p
  var body: some View {
    let label = RelayAutomatic.label(prompt) ?? ""
    Button { showsWhy.toggle() } label: {
      HStack(spacing: 6) {
        BrokMark(size: 11)
        Text(label).font(UIStyle.micro).foregroundStyle(p.faint).lineLimit(1).truncationMode(.tail)
        InterfaceIcon(systemName: "info.circle", size: 10).foregroundStyle(p.faint)
      }.contentShape(Rectangle())
    }.buttonStyle(AssistantPressStyle())
      .help("Why you're seeing this")
      .accessibilityLabel(label)
      .accessibilityHint("Shows why you're seeing this")
      .popover(isPresented: $showsWhy, arrowEdge: .bottom) {
        VStack(alignment: .leading, spacing: 10) {
          Text("Why you're seeing this").font(UIStyle.bodyStrong)
          Text(RelayAutomatic.why(kind)).font(UIStyle.meta).foregroundStyle(p.secondary)
            .fixedSize(horizontal: false, vertical: true)
          if kind != .macAccess {
            Button("Open Settings › Brok") {
              showsWhy = false
              RelayController.shared?.openSettings("Relay")
            }.buttonStyle(PillButton(kind: .tinted, small: true))
          }
        }.padding(14).frame(width: 260, alignment: .leading)
      }
  }
}

@MainActor enum SendMotion {
  static var origins: [String: CGRect] = [:]
  static func register(_ id: String, from frame: CGRect) {
    guard !frame.isEmpty else { return }
    origins[id] = frame
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { origins[id] = nil }
  }
}

@MainActor private struct ArrivingBubble: ViewModifier {
  let id: String
  @State private var offset = CGSize.zero
  @State private var shown: Bool
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.brokReducedEffects) private var previewReducedEffects
  init(id: String) {
    self.id = id
    _shown = State(initialValue: SendMotion.origins[id] == nil)
  }
  func body(content: Content) -> some View {
    content.offset(offset).opacity(shown ? 1 : 0)
      .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
        guard !shown else { return }
        guard let start = SendMotion.origins.removeValue(forKey: id) else { shown = true; return }
        let reduce = systemReduceMotion || previewReducedEffects
        if !reduce {
          offset = CGSize(width: start.midX - frame.midX, height: start.midY - frame.midY)
        }
        DispatchQueue.main.async {
          withAnimation(reduce ? .easeOut(duration: 0.1) : .spring(response: 0.34, dampingFraction: 0.88, blendDuration: 0.12)) {
            offset = .zero
            shown = true
          }
        }
      }
  }
}

#if DEBUG
  /// Brok's message list alone in a bottom-anchored scroll view, as the chat column holds it,
  /// for `checkTranscriptWindow`. Synthetic messages only.
  struct RelayMessagesCheckHost: View {
    /// At most this many native text views with only the newest messages drawn.
    static let newestTextViews = 3 * RelayMessages.newest
    let messages: [AgentMessage]
    var body: some View {
      RelayChatScroll(thread: "synthetic-long", sent: 0, reduce: true) { _ in
        RelayMessages(messages: messages, working: false, phase: nil, p: Palette.dusk)
          .padding(16).frame(maxWidth: AssistantMetrics.column + 32).frame(maxWidth: .infinity)
      }
    }
  }
#endif

struct RelayMessages: View {
  /// Brok keeps one conversation: its newest 16 messages are in this layout, and the older
  /// ones are built above them as the person scrolls up (`EarlierPages`).
  @StateObject private var pages = EarlierPages()
  static let newest = 16
  /// A row's layout reads this many messages on each side of it.
  static let context = 12
  /// One selection for the whole conversation: a drag runs across bubbles, as in Messages.
  @State private var selection = MessageSelection()
  /// Try again's earlier replies: stepping back redraws the newest bubble (`replyFacts`).
  @ObservedObject private var replyVersions = ReplyVersionBook.shared
  let messages: [AgentMessage]
  let working: Bool
  let phase: String?
  let p: Palette
  /// This turn's answered approvals (they reset with each message), placed after the message
  /// that started the turn, so “You allowed this” reads before the reply that followed it.
  var answered: [RelayOrchestrator.AnsweredApproval] = []
  /// A new chat offers a few things to try; a click asks Brok.
  var suggest: ((String) -> Void)? = nil
  /// Things to try with the apps the person connected (BrokIdeas), shown before the examples.
  var ideas: [BrokIdea] = []
  /// The question and its line over the examples (Brok full draws its own, larger, above).
  var showsTitle = true
  /// Beside a tab, the greeting by the hour over the question, as Brok full has it.
  var greets = false
  /// Beside a web page with the page chip: the title and examples are about the page.
  var aboutPage = false
  /// The phase under the reply. Unused now: in the window and in the ⌥Space bar the status line
  /// above the composer has it, with Stop.
  var floating = false
  /// Task cards with the message that started their turn: each sits after that turn's last
  /// message. Cards whose turn is not among the messages shown sit above them.
  var cards: [RelayTaskCardSlot] = []
  var card: ((String, Bool) -> AnyView)? = nil
  /// The latest brief's “Waiting on you”: a read-only card after that brief's reply.
  var brief: RelayOrchestrator.BriefWaiting? = nil
  /// Scrolls Brok's chat to an open approval card; `openCards` are the cards still open.
  var goToCard: ((UUID) -> Void)? = nil
  var openCards: Set<UUID> = []
  /// Undo on a condensed divider, by the summary's id; absent while Brok replies.
  var undoCondense: ((String) -> Void)? = nil
  /// Edit and rerun on a message of the user's, by its id, with the saved words
  /// (RelayOrchestrator.rerun); absent while the turn is being handed to the AI app. A refusal
  /// it gives back keeps the editor open with its words, and the editor says it.
  var edit: ((String, String) -> String?)? = nil
  /// Assistants this chat's assistant can hand work to, for "Ask Writer to Continue" on each
  /// message (the card opens with the message's words), and the drag onto a sidebar row.
  var handoffTargets: [(id: String, name: String)] = []
  var handOff: ((String, String) -> Void)? = nil
  /// The team chat's speaker: the answering assistant. Its messages are group messages, with its
  /// name and picture.
  var speaker: RelayProfile? = nil
  /// The chat's own assistant: its replies are bubbles (nil draws them as a run of text).
  var face: RelayProfile? = nil
  /// Every assistant, for the faces in system lines.
  var profiles: [RelayProfile] = []
  /// For a receipt's buttons; no receipt card shows without it.
  var relay: RelayOrchestrator? = nil
  /// The newest turn's work (RunTrail), above its reply; it stands in for the typing line.
  var trail: AnyView? = nil
  /// Sends a quick-reply chip's words as the person's message; nil hides the chips.
  var chipSend: ((String) -> Void)? = nil
  /// Try again on the newest reply (the person's last words, once more); nil hides it.
  var retry: (() -> Void)? = nil
  /// Read aloud on a reply; nil hides it.
  var speak: ((String) -> Void)? = nil
  /// The chat's assistant's job, for the empty chat's welcome (`ai-welcome`); nil keeps the
  /// question and the examples.
  var job: String? = nil
  /// The message whose words are open in place.
  @State private var editing: String?
  static let examples = [
    "What’s on my calendar today?",
    "Remind me at 5 pm to stretch",
    "Find the best-rated ramen near me",
    "Remember that I prefer short answers",
  ]
  static let pageExamples = [
    "Summarize this page",
    "What should I know before I act on this?",
    "Find the contact details on this page",
    "Remind me to come back to this tomorrow",
  ]
  /// Four suggestions: about the page beside it; else the connected apps' ideas first, then the
  /// general examples.
  private var shownExamples: [BrokIdea] {
    if aboutPage { return Self.pageExamples.map { BrokIdea(app: nil, text: $0) } }
    // A general example an idea already covers ("What’s on my calendar today?") is left out.
    let taken: Set<String> = Set(ideas.map { $0.text.lowercased() })
    let general: [BrokIdea] = Self.examples
      .filter { !taken.contains($0.replacingOccurrences(of: "’", with: "'").lowercased()) }
      .map { BrokIdea(app: nil, text: $0) }
    return Array((ideas + general).prefix(4))
  }
  /// Forms answered in this chat, each shown after the message that started its turn.
  private var answeredForms: [RelayOrchestrator.AnsweredQuestion] {
    guard let relay = RelayOrchestrator.shared else { return [] }
    return relay.answeredQuestions.filter { $0.threadID == relay.threadID }
  }
  var body: some View {
    Group { list }.environment(\.messageSelection, selection)
  }
  /// Where `message` sits in the conversation, for the one selection's reading order.
  private func order(_ message: AgentMessage) -> Int { messages.firstIndex { $0.id == message.id } ?? messages.count }
  @ViewBuilder private var list: some View {
    let thread: String = relay?.threadID ?? ""
    let start: Int = pages.liveStart(in: messages, thread: thread, newest: Self.newest)
    let first: Int = max(0, start - Self.context)
    let layout: RelayMessageLayout = layOut(Array(messages[first...]), offset: first, drawnFrom: start - first)
    // Brok keeps one conversation: older messages come in ahead of a reader scrolling up.
    if start > 0 {
      // Once per update, not per older row: which message has the newest receipts.
      let lastReceipt: Int = messages.lastIndex { !($0.receipts ?? []).isEmpty } ?? -1
      EarlierMessagesRegion(pages: pages, rows: EarlierRows(thread: thread, messages: messages, liveStart: start,
                                                            font: AssistantType.meta) { index in
        olderRow(index, lastReceipt: lastReceipt)
      })
    }
    if messages.isEmpty { emptyTop }
    if let card {
      ForEach(layout.above, id: \.self) { id in card(id, id == layout.order.first) }
    }
    ForEach(Array(layout.shown.enumerated()).dropFirst(start - first), id: \.element.id) { index, message in
      messageRow(message, index: index, layout: layout)
      if let trail, index == layout.trailAfter { trail }
    }
    if layout.turnStart == nil { answeredLines }
    if let trail {
      if layout.trailAfter == nil { trail }
    } else {
      typingRow(layout.shown)
    }
    if working, floating, let phase { phaseRow(phase) }
  }

  // MARK: the parts of the message list (each its own small view builder)

  /// Where things go in the messages shown, worked out once per draw. `shown` starts at `offset`
  /// in the conversation; the rows drawn start `drawnFrom` into it, the rest being context.
  private func layOut(_ shown: [AgentMessage], offset: Int = 0, drawnFrom: Int = 0) -> RelayMessageLayout {
    // The newest turn among the rows drawn, not the context before them.
    let turnStart: Int? = shown.indices.last { $0 >= drawnFrom && shown[$0].role == "you" }
    let asked: [AgentMessage] = shown[min(drawnFrom, shown.count)...].filter { $0.role == "you" }
    let placed: Set<String> = Set(asked.map(\.id))
    let above: [String] = cards.filter { !placed.contains($0.after) }.map(\.threadID)
    let later: [String] = asked.flatMap { message in cards.filter { $0.after == message.id }.map(\.threadID) }
    // Only the newest brief: the morning prompt reads the same every day.
    let briefAsk: String? = brief.flatMap { brief in shown.last { $0.role == "you" && $0.text == brief.prompt }?.id }
    let trailAfter: Int? = turnStart.map { start in
      (shown.indices.first { $0 > start && shown[$0].role == "assistant" } ?? shown.count) - 1
    }
    return RelayMessageLayout(
      shown: shown, offset: offset, count: messages.count, turnStart: turnStart, trailAfter: trailAfter, above: above,
      order: above + later, briefAsk: briefAsk, turnBreaks: ChatTurns.breaks(shown))
  }
  /// `messages[index]` as an older row (EarlierPages), laid out with the messages around it. It
  /// is drawn again when it or its neighbours change, or Edit, Undo, the unread line, the assistant,
  /// or whether its receipts are still the newest (`lastReceipt`: the last message with any, or -1).
  private func olderRow(_ index: Int, lastReceipt: Int) -> EarlierRow {
    let first: Int = max(0, index - Self.context)
    let last: Int = min(messages.count - 1, index + Self.context)
    let near: [AgentMessage] = Array(messages[max(0, index - 1)...min(messages.count - 1, index + 1)])
    let message: AgentMessage = messages[index]
    // Checked on every update of the chat, so only what is cheap to compare.
    let key = RelayOlderKey(near: near, editing: editing == message.id, editable: edit != nil,
                            undoable: undoCondense != nil,
                            unread: relay.map { $0.unreadFrom[$0.threadID] == message.id } ?? false,
                            face: face?.id, speaker: speaker?.id, newestReceipt: lastReceipt <= index)
    return EarlierRow(key: EarlierRowKey(key)) {
      let around: RelayMessageLayout = olderLayout(Array(messages[first...last]), offset: first)
      return AnyView(messageRow(message, index: index - first, layout: around))
    }
  }
  /// An older row's layout: the newest turn's lines, cards and status are not its to draw.
  private func olderLayout(_ shown: [AgentMessage], offset: Int) -> RelayMessageLayout {
    RelayMessageLayout(shown: shown, offset: offset, count: messages.count, older: true, turnStart: nil, trailAfter: nil,
                       above: [], order: [], briefAsk: nil, turnBreaks: ChatTurns.breaks(shown))
  }
  /// An empty chat: the assistant's welcome (`ai-welcome`), or the question and the examples.
  @ViewBuilder private var emptyTop: some View {
    if let face, let job, !aboutPage {
      AssistantWelcomeHeader(profile: face, name: face.name, job: job, chips: shownExamples.map(\.text), ask: suggest)
    } else {
      emptyChat
    }
  }
  /// One message, then what follows it: the turn's answered cards, its task cards and the brief's
  /// waiting card.
  @ViewBuilder private func messageRow(_ message: AgentMessage, index: Int, layout: RelayMessageLayout) -> some View {
    let next: AgentMessage? = index + 1 < layout.shown.count ? layout.shown[index + 1] : nil
    let endsTurn: Bool = next == nil || next?.role == "you"
    let asked: String? = layout.shown[...index].last(where: { $0.role == "you" })?.id
    if layout.turnBreaks.contains(message.id) {
      Color.clear.frame(height: AssistantMetrics.turnGap - 2 * AssistantMetrics.turnInnerGap).accessibilityHidden(true)
    }
    if let relay, relay.unreadFrom[relay.threadID] == message.id {
      // The away card reads the Tasks tab's list, which starts on first attach.
      UnreadLine().onAppear { BrokSessions.shared.attach(relay: relay) }
      AwaySummaryCard(relay: relay, firstUnreadAt: message.sentAt, goToCard: goToCard)
    }
    if MessageTimeline.startsGroup(message.sentAt, after: index > 0 ? layout.shown[index - 1].sentAt : nil), let at = message.sentAt {
      MessageTimeLine(at: at)
    }
    messageBody(message, index: index, next: next, layout: layout)
    if index == layout.turnStart { answeredLines }
    // A form Brok asked in this turn and the person's answer, after the message that started it.
    ForEach(answeredForms.filter { $0.after == message.id }) { form in AnsweredQuestionChips(answered: form, p: p) }
    // An older turn's task cards stay above the newest messages (`layout.above`), where they were.
    if let card, endsTurn, let asked, !layout.older {
      ForEach(cards.filter { $0.after == asked }.map(\.threadID), id: \.self) { id in card(id, id == layout.order.first) }
    }
    // Only when something waits: a card that says nothing waits is not part of the conversation.
    if let brief, !brief.items.isEmpty, let briefAsk = layout.briefAsk, endsTurn, asked == briefAsk {
      BrokBriefWaitingCard(items: brief.items, open: openCards, goTo: goToCard, p: p)
    }
  }
  @ViewBuilder private func messageBody(_ message: AgentMessage, index: Int, next: AgentMessage?, layout: RelayMessageLayout) -> some View {
    let quiet: Bool = next.map { $0.role == "assistant" && RelayAutomatic.isQuiet(reply: $0.text) } ?? false
    if let swarm = message.swarm, let library = relay?.browser.library {
      SwarmChatCard(link: swarm, library: library, fallbackLine: message.line)
    } else if let range = message.condensed {
      CondensedDivider(summary: message, range: range, userWidth: 280,
                       undo: undoCondense == nil ? nil : { undoCondense?(message.id) })
    } else if let line = message.line, !line.isEmpty {
      // Brok's own line: the centred capsule with the faces it names, a folded line that opens
      // to its words, or a warning about an assistant's held-back answer.
      HostLineView(message: message, profiles: profiles)
    } else if message.role == "you", let automatic = RelayAutomatic.kind(of: message.text) {
      // Brok started this turn itself: never the prompt. A check-in or the brief is just its
      // next message; any other turn says what started it and why. Nothing at all when it had
      // nothing to say.
      if !quiet, RelayAutomatic.showsLine(automatic) { AutomaticTurnLine(prompt: message.text, kind: automatic).padding(.top, 4) }
    } else if message.role == "assistant", RelayAutomatic.hidesReply(message, after: layout.shown[..<index]) {
      EmptyView()
    } else if message.role == "you" {
      // Messages in a row sit close together, as one run.
      let joined: Bool = index > 0 && layout.shown[index - 1].role == "you"
        && RelayAutomatic.kind(of: layout.shown[index - 1].text) == nil && layout.shown[index - 1].attached == nil
      personMessage(message, tail: next.map { $0.role != "you" || RelayAutomatic.kind(of: $0.text) != nil } ?? true,
                    status: layout.older ? nil : personStatus(index: index, in: layout.shown))
        .padding(.top, joined ? AssistantMetrics.bubbleGap - AssistantMetrics.turnInnerGap : 0)
    } else if Self.drawsReply(message) {
      assistantMessage(message, index: index, layout: layout)
    }
  }
  /// Under the person's newest message: Seen once the AI app has started answering, Sent until
  /// then, Not sent when its turn could not start. Nothing under an older message, or when a turn
  /// ended with no answer.
  private func personStatus(index: Int, in shown: [AgentMessage]) -> ChatReading.PersonStatus? {
    let later: ArraySlice<AgentMessage> = shown[(index + 1)...]
    guard !later.contains(where: { $0.role == "you" && RelayAutomatic.kind(of: $0.text) == nil }) else { return nil }
    if relay?.unsent.contains(shown[index].id) == true { return .notSent }
    // Only the chat's own answer says it has seen: another assistant may have written first.
    let entries: [ChatReading.Entry] = later.filter { $0.from == nil }.map(RelayMessagesReading.entry)
    if ChatReading.personSeen(after: entries) { return .seen }
    return working ? .sent : nil
  }
  /// The message a bubble answers: saved on the reply, or while it streams read from its tag.
  private func quoted(_ piece: ChatBubbles.Piece, in reply: AgentMessage) -> AgentMessage? {
    var answered: AgentMessage?
    if let id = reply.replies?[String(piece.id)] {
      answered = messages.first { $0.id == id }
    } else if let tag = piece.replyTag, let at = messages.firstIndex(where: { $0.id == reply.id }) {
      answered = AgentMessage.burst(before: at, in: messages).first { $0.burstIndex == tag }
    }
    return answered?.text.isEmpty == false ? answered : nil
  }
  /// Every answered approval as a small chip, after the message that started the turn (allowed,
  /// declined, skipped or expired). The latest one still carries the approval hint's anchor.
  private var answeredLines: some View {
    // An answer given in another chat stays there.
    let here = answered.filter { $0.threadID == nil || relay == nil || $0.threadID == relay?.threadID }
    return ForEach(here) { answer in
      RelayAnsweredLine(answer: answer, p: p)
      if answer.id == here.last?.id { BrokApprovalHintAnchor() }
    }
  }
  /// The assistant works and has written nothing yet: Grok's activity line, at once.
  @ViewBuilder private func typingRow(_ shown: [AgentMessage]) -> some View {
    let waiting: Bool = shown.last.map { $0.role != "assistant" || $0.text.isEmpty } ?? true
    if working, waiting, let face = speaker ?? face {
      // Said once for this turn: the turn's message from the person names it.
      let asked: AgentMessage? = shown.last(where: { $0.role == "you" })
      let turn: String = asked?.id ?? face.id
      // In a team chat, the line sits beside the picture of whoever is working.
      HStack(alignment: .bottom, spacing: speaker == nil ? 0 : GroupFace.gap) {
        if let speaker { GroupFace(profile: speaker) }
        TypingRow(name: face.name, profile: speaker == nil ? face : nil, caption: phase, since: asked?.sentAt,
                  announceKey: "\(face.id):\(turn)")
      }
    }
  }
  private func phaseRow(_ phase: String) -> some View {
    HStack(spacing: 6) {
      ProgressView().controlSize(.mini)
      Text(phase).font(AssistantType.meta).foregroundStyle(p.secondary).lineLimit(1)
    }
  }

  /// An assistant's message draws when it has words or anything the host put on it: receipts, an
  /// ended plan, a dashboard, a routine offer, connect links or chips.
  nonisolated static func drawsReply(_ message: AgentMessage) -> Bool {
    // "Needs you" about another app's session, including texts saved before the row: the row at
    // the chat's foot says it while it is true (`WaitingSessionsRow`), so the line never draws.
    if message.notice == true, message.waitingSession != nil { return false }
    if !message.text.isEmpty || message.plan != nil { return true }
    if message.siteID != nil || message.dashboard != nil || message.routineOffer != nil || message.post != nil || message.view?.isValid == true { return true }
    // Notes kept draw nothing (ReceiptBlock), so they alone do not make a message show.
    let receipts: Bool = (message.receipts ?? []).contains { $0.kind != .memorySaved }
    let connect: Bool = !(message.connect ?? []).isEmpty
    let chips: Bool = !(message.chips ?? []).isEmpty
    return receipts || connect || chips
  }

  /// The words a reply shows: without its chips line, its idea lines and a bare DONE. Empty when it
  /// draws no bubble, which may still leave it a receipt or another card.
  static func shownWords(_ message: AgentMessage, after earlier: ArraySlice<AgentMessage>) -> String {
    if RelayAutomatic.hidesReply(message, after: earlier) { return "" }
    // A "Sessions finished" card is its rows; its words are for copying and search.
    if message.notice == true, message.finished != nil { return "" }
    // A report drawn as its row (`FinishReportRow`); its words are for copying and search.
    if message.notice == true, message.report != nil { return "" }
    if message.notice == true, message.aboutSession != nil { return SessionReport.display(message.text) }
    let parsed: QuickReplies.Parsed = QuickReplies.parse(message.text)
    let words: String = ideas(message, after: earlier).isEmpty ? parsed.text : RelayProactive.withoutIdeas(parsed.text)
    return HostFacts.hides(words) ? "" : words
  }

  /// An empty chat: the question, its line and the things to try.
  @ViewBuilder private var emptyChat: some View {
    VStack(alignment: .leading, spacing: 10) {
      if showsTitle {
        if greets { Text(BrokGreeting.text()).font(AssistantType.meta).foregroundStyle(p.secondary) }
        Text(aboutPage ? "Ask about this page, or anything else." : "What can I do for you?").font(AssistantType.title)
        Text("Ask in your own words. Brok answers, works in your Mac apps and on the web, and takes on bigger jobs while you keep going.")
          .font(AssistantType.meta).foregroundStyle(p.secondary).fixedSize(horizontal: false, vertical: true)
      }
      if let suggest {
        VStack(alignment: .leading, spacing: 6) {
          ForEach(shownExamples, id: \.self) { example in
            Button { suggest(example.text) } label: {
              HStack(spacing: 8) {
                if let app = example.app {
                  IdeaIcon(app: app, size: 14)
                } else {
                  InterfaceIcon(systemName: "arrow.up.right", size: 11).foregroundStyle(p.faint)
                }
                Text(example.text).font(AssistantType.body).foregroundStyle(p.ink)
              }.padding(.horizontal, 12).padding(.vertical, 7)
                .background(p.wash(0.05), in: Capsule())
                .contentShape(Capsule())
            }.buttonStyle(AssistantPressStyle()).accessibilityLabel("Ask: \(example.text)")
          }
        }.padding(.top, 4)
      }
    }.padding(.vertical, 16)
      // Brok full: the examples sit centred under its question.
      .frame(maxWidth: showsTitle ? nil : .infinity, alignment: showsTitle ? .leading : .center)
  }

  /// The person's words: the boards' bubble at the trailing edge, with Reply and ⋯ (Copy, Save as
  /// shortcut, Edit) on hover, and the names of what rode with it.
  @ViewBuilder private func personMessage(_ message: AgentMessage, tail: Bool, status: ChatReading.PersonStatus?) -> some View {
    MessageHoverControls { hovered in
      HStack {
        // Words already keep their hover controls on the left; a second gap squeezed them in a narrow pane.
        Spacer(minLength: message.text.isEmpty || editing == message.id ? 80 : 0)
        if editing == message.id, let edit {
          MessageEditor(text: message.text, attached: message.attached?.isEmpty == false,
                        changedFiles: MessageEdit.laterFileChanges(from: message.id, in: messages),
                        save: {
                          let refusal = edit(message.id, $0)
                          if refusal == nil { editing = nil }
                          return refusal
                        }, cancel: { editing = nil })
        } else {
          VStack(alignment: .trailing, spacing: 4) {
            // Chips sent alone show only their names: no empty bubble, and no words you never typed.
            if !message.text.isEmpty {
              // Beside the bubble on hover, so they leave no gap under it.
              HStack(spacing: 6) {
                MessageActions(text: message.text, saveShortcut: true, edit: edit == nil ? nil : { editing = message.id })
                  .opacity(hovered ? 1 : 0).offset(x: hovered ? 0 : 6)
                  .animation(MessageMotion.controls, value: hovered)
                  .allowsHitTesting(hovered).accessibilityHidden(!hovered)
                HStack(alignment: .bottom, spacing: 8) {
                  MessageTime(date: message.sentAt, shown: hovered, trailing: true)
                  PersonBubble(text: message.text, tail: tail)
                    // Words that did not go read as not sent, as a held message does.
                    .opacity(relay?.unsent.contains(message.id) == true ? 0.6 : 1)
                    .environment(\.messageSelectionPrefix, [order(message)])
                    .accessibilityAction(named: "Reply") { MessageActions.reply(message.text, mine: true) }
                    .accessibilityAction(named: "Save as shortcut") { ShortcutBook.offer(message.text) }
                    // Edit is hidden from VoiceOver until hover; this keeps it reachable.
                    .accessibilityActions { if edit != nil { Button("Edit message") { editing = message.id } } }
                }
              }
            }
            // Pictures the person sent, as they look; Copy Image and Open are on each.
            if let images = message.images, !images.isEmpty {
              HStack(spacing: 6) {
                ForEach(images, id: \.self) { MessageImage(source: $0, alt: "Your picture", thumbnail: true) }
              }
            }
            // What rode with it as untrusted data: its chip's name, never its text.
            ForEach(message.attached ?? [], id: \.self) { title in
              HStack(spacing: 5) {
                InterfaceIcon(systemName: "paperclip", size: 10).foregroundStyle(p.secondary)
                Text(title).font(AssistantType.meta).foregroundStyle(p.secondary).lineLimit(1)
              }.padding(.horizontal, 8).frame(height: 22).background(p.track, in: Capsule())
                .accessibilityElement(children: .combine).accessibilityLabel("Attached: \(title)")
            }
            if let status { PersonStatusLine(status: status) }
          }
          .modifier(HandoffMessageMenu(id: message.id, text: message.text, targets: handoffTargets, handOff: handOff))
        }
      }
    }
    .modifier(ArrivingBubble(id: message.id))
  }

  /// A reply: the chat's assistant's words (a group message with its name in a team
  /// chat, or when another assistant wrote it, `AgentMessage.from`), then its receipts, its ended
  /// plan, its connect card or chips and, under the newest reply, its quick-reply chips and actions.
  @ViewBuilder private func assistantMessage(_ message: AgentMessage, index: Int, layout: RelayMessageLayout) -> some View {
    let reply: RelayReplyFacts = replyFacts(message, index: index, layout: layout)
    if message.id.hasPrefix("research-"), let relay {
      ResearchStoryReport(research: relay.research, message: message)
    } else {
      replyRow(reply, layout: layout)
    }
    // A check-in's ideas (IDEA lines): each as a card with Do it and Not now, under its words.
    if let relay, !reply.ideas.isEmpty {
      ForEach(reply.ideas) { IdeaCard(idea: $0, relay: relay) }
    }
    replyCards(reply, shown: layout.shown)
    replyFoot(reply)
  }
  /// A reply's place in its run, its shown words and chips, worked out once for its parts.
  private func replyFacts(_ message: AgentMessage, index: Int, layout: RelayMessageLayout) -> RelayReplyFacts {
    let shown: [AgentMessage] = layout.shown
    // The newest message of the whole conversation, which a layout may not reach.
    let newest: Bool = layout.offset + index == layout.count - 1
    let previous: AgentMessage? = index > 0 ? shown[index - 1] : nil
    // A message with no bubble (one only just begun, a bare DONE, a lone receipt) leaves the tail
    // on the last bubble.
    let followed: AgentMessage? = shown.indices[(index + 1)...].first { later in
      let candidate: AgentMessage = shown[later]
      return candidate.role != "assistant" || candidate.line != nil || !Self.shownWords(candidate, after: shown[..<later]).isEmpty
    }.map { shown[$0] }
    let first: Bool = previous.map { $0.role != "assistant" || $0.line != nil || $0.from != message.from } ?? true
    let last: Bool = followed.map { $0.role != "assistant" || $0.line != nil || $0.from != message.from } ?? true
    let parsed: QuickReplies.Parsed = QuickReplies.parse(message.text)
    // A reply to Brok's own check-in or brief: its idea lines show as cards, not words.
    let ideas: [RelayProactive.Idea] = Self.ideas(message, after: shown[..<index])
    // A bare DONE (a turn whose receipt says it all) stays hidden, while it streams too.
    let words: String = Self.shownWords(message, after: shown[..<index])
    // The newest reply shows the version the person stepped to (`MessageActions`).
    let text: String = newest && message.from == nil && !words.isEmpty ? replyVersions.text(current: words) : words
    // Chips the host kept on the message (after the turn), else a CHIPS: line still in its words.
    let chips: [String] = message.chips ?? parsed.chips
    let later: ArraySlice<AgentMessage> = messages[min(messages.count, layout.offset + index + 1)...]
    let newestReceipt: Bool = !later.contains { !($0.receipts ?? []).isEmpty }
    let started: RelayAutomatic.Kind? = shown[..<index].last(where: { $0.role == "you" })
      .flatMap { RelayAutomatic.kind(of: $0.text) }
    return RelayReplyFacts(
      message: message, index: index, first: first, last: last, newest: newest,
      text: text, chips: chips, newestReceipt: newestReceipt,
      ideas: ideas, spokeFirst: started.flatMap { RelayAutomatic.showsLine($0) ? nil : $0 })
  }
  /// The ⋯ menu's last item on a reply to Brok's own check-in or brief: the brief's switch is on
  /// Settings › Assistants, and how often an assistant speaks first is on its own page.
  private func firstSettings(_ reply: RelayReplyFacts) -> (title: String, open: () -> Void)? {
    guard let kind = reply.spokeFirst, let title = RelayAutomatic.settingsTitle(kind) else { return nil }
    let assistant: String? = face?.id ?? relay?.team.mainProfileID
    return (title, {
      if kind != .brief, let assistant { AssistantSettingsKey.open(assistant) } else { RelayController.shared?.openSettings("Relay") }
    })
  }
  /// The reply's words: another assistant's group bubble, the team speaker's, or the chat's own
  /// assistant's bubbles.
  @ViewBuilder private func replyRow(_ reply: RelayReplyFacts, layout: RelayMessageLayout) -> some View {
    let message: AgentMessage = reply.message
    let author: RelayProfile? = message.from.flatMap { id in profiles.first(where: { $0.id == id }) }
    if reply.text.isEmpty {
      EmptyView()
    } else if let author {
      // Another assistant's answer: its name; its words are its own, as text.
      GroupMessageRow(profile: author, showsName: reply.first, tail: reply.last, showsFace: speaker != nil) {
        Text(verbatim: reply.text).font(AssistantType.bubble).foregroundStyle(p.ink).lineSpacing(4)
          .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
      }
      .accessibilityElement(children: .combine)
      .accessibilityLabel("\(author.name) answered: \(reply.text)")
    } else if let speaker {
      replyPieces(message, text: reply.text, newest: reply.newest) { piece, isLast in
        GroupMessageRow(profile: speaker, showsName: reply.first && piece.id == 0,
                        tail: reply.last && isLast, showsFace: true,
                        hugging: piece.kind == .words ? piece.text : nil) {
          pieceBody(piece, message)
        }
      }
      .modifier(HandoffMessageMenu(id: message.id, text: message.text, targets: handoffTargets, handOff: handOff))
    } else if face != nil {
      ownReplyRow(reply)
    } else {
      // No assistant, no bubbles: paragraphs at the reply size, as a run of text.
      replyPieces(message, text: reply.text, newest: reply.newest, spacing: 12) { piece, _ in
        pieceBody(piece, message, metrics: .assistant)
      }
      .modifier(HandoffMessageMenu(id: message.id, text: message.text, targets: handoffTargets, handOff: handOff))
    }
  }
  /// The chat's own assistant's reply, a bubble at a time, the tail on the last. Reply and ⋯
  /// (Copy, Try again, Read aloud) sit beside its last bubble on hover or while one holds the keyboard, and
  /// VoiceOver has them as actions.
  private func ownReplyRow(_ reply: RelayReplyFacts) -> some View {
    let message: AgentMessage = reply.message
    let live: Bool = working && reply.newest
    let again: (() -> Void)? = reply.newest && !working ? retry : nil
    return MessageHoverControls { hovered in
      Group {
        if !live, let visual = ReplyStoryPresentation(text: reply.text) {
          ReplyStoryCard(story: visual.story, details: visual.details, sourceLine: ReplySources.line(message.read))
            .overlay(alignment: .topTrailing) { replyActions(reply, retry: again, hovered: hovered) }
        } else {
          replyPieces(message, text: reply.text, newest: reply.newest) { piece, isLast in
            if piece.kind == .words {
              BrokReplyBubble(text: piece.text, tail: reply.last && isLast) {
                pieceBody(piece, message)
              } accessory: {
                if isLast && !live {
                  HStack(alignment: .bottom, spacing: 8) {
                    MessageTime(date: message.sentAt, shown: hovered, trailing: false)
                    replyActions(reply, retry: again, hovered: hovered)
                  }
                }
              }
            } else {
              pieceBody(piece, message).frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .topTrailing) {
                  if isLast && !live { replyActions(reply, retry: again, hovered: hovered) }
                }
            }
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .accessibilityElement(children: .contain)
    .accessibilityAction(named: "Copy") { MessageActions.copy(ChatBubbles.plain(reply.text)) }
    .accessibilityAction(named: "Reply") { MessageActions.reply(ChatBubbles.plain(reply.text)) }
    .accessibilityActions {
      if let again { Button("Try again", action: again) }
      if let speak { Button("Read aloud") { speak(ChatBubbles.plain(reply.text)) } }
    }
    .modifier(HandoffMessageMenu(id: message.id, text: message.text, targets: handoffTargets, handOff: handOff))
  }
  /// Reply and ⋯, beside the reply's last bubble, so they read as the reply's.
  private func replyActions(_ reply: RelayReplyFacts, retry: (() -> Void)?, hovered: Bool) -> some View {
    MessageActions(text: ChatBubbles.plain(reply.text), retry: retry, speak: speak, settings: firstSettings(reply))
      .opacity(hovered ? 1 : 0).offset(x: hovered ? 0 : -6)
      .animation(MessageMotion.controls, value: hovered)
      .allowsHitTesting(hovered).accessibilityHidden(!hovered)
  }
  /// Start on the newest reply's plan while this chat waits for the person's yes to it: the words
  /// go as the person's own message, the way a quick-reply chip does.
  private var planStart: ((String) -> Void)? {
    guard let chipSend, let relay, ComposerContext.shared.awaitingApproval.contains(relay.threadID), !working else { return nil }
    return chipSend
  }
  /// What the host put on the reply: its dashboard (open on the newest reply), its
  /// receipts, its ended plan, its connect card or chips, and a routine offer.
  @ViewBuilder private func replyCards(_ reply: RelayReplyFacts, shown: [AgentMessage]) -> some View {
    let message: AgentMessage = reply.message
    if let siteID = message.siteID {
      SavedSiteCard(id: siteID)
    } else if let spec = message.dashboard {
      DashboardCard(spec: spec, chips: ["Update it"], ask: dashboardUpdate(spec), open: reply.newest)
    }
    if let draft = message.post {
      PostDraftCard(draft: draft)
    }
    if let tree = message.view {
      UITreeCard(tree: tree, id: message.id, send: chipSend)
    }
    if let receipts = message.receipts, !receipts.isEmpty, let relay {
      ReceiptBlock(receipts: receipts, replyText: reply.text, relay: relay, showsUndo: reply.newestReceipt)
    }
    if let plan = message.plan {
      FoldedPlanRow(plan: plan, start: reply.newest ? planStart : nil)
    }
    if let links = message.connect, !links.isEmpty {
      connectOffer(links, message: message, index: reply.index, shown: shown)
    }
    // "Make it a routine?" (board 13).
    if let offer = message.routineOffer, let relay {
      RoutineOfferCard(offer: offer, relay: relay)
    }
    // A finished session's pictures (SessionReport): its first and last, before and after.
    if message.notice == true, let pictures = message.images, !pictures.isEmpty {
      HStack(alignment: .top, spacing: 8) {
        ForEach(pictures, id: \.self) { MessageImage(source: $0, alt: "Screenshot from that session") }
      }.frame(maxWidth: AssistantMetrics.replyMax, maxHeight: 220, alignment: .leading)
    }
    // A report's reel: a session's lines, tests and what it made, or yesterday's under the brief.
    // No Listen: the figures say it at a glance.
    // A finished session's report is one row that opens to the rest, its reel inside.
    if message.notice == true, let report = message.report {
      FinishReportRow(report: report, reel: message.reel, agent: relay?.agent)
    } else if let reel = message.reel {
      ReportReelCard(reel: reel)
    }
    // Turns in other apps that ended with nothing to report: one row each (`SessionFinishesCard`).
    if message.notice == true, let rows = message.finished, !rows.isEmpty {
      SessionFinishesCard(rows: rows, agent: relay?.agent)
    }
  }
  /// Under the newest reply, once it ends: its quick-reply chips and its actions.
  @ViewBuilder private func replyFoot(_ reply: RelayReplyFacts) -> some View {
    if reply.newest, !working, let chipSend, !reply.chips.isEmpty {
      QuickReplyChips(chips: reply.chips, send: chipSend)
    }
    // The chat's own assistant has them on hover (`ownReplyRow`).
    if reply.newest, !working, !reply.text.isEmpty, reply.message.from == nil, speaker != nil || face == nil {
      MessageActions(text: ChatBubbles.plain(reply.text), retry: retry, speak: speak, settings: firstSettings(reply))
    }
  }

  /// A dashboard's one chip, "Update it": it asks for that dashboard again in the person's words.
  /// None while no chip can send (the live turn).
  private func dashboardUpdate(_ spec: DashboardSpec) -> ((String) -> Void)? {
    guard let chipSend else { return nil }
    let title: String = spec.title
    return { _ in chipSend("Update the \(title) dashboard") }
  }

  /// One app to connect is its card in the chat; several are chips. Once connected, the card
  /// carries the person's words of that turn on, once, and only words the person wrote.
  @ViewBuilder private func connectOffer(_ links: [ConnectLink], message: AgentMessage, index: Int, shown: [AgentMessage]) -> some View {
    let secrets: [ConnectLink] = links.filter { $0.kind == .secret }
    let apps: [ConnectLink] = links.filter { $0.kind != .secret }
    if let relay {
      ForEach(secrets, id: \.app) { link in secretOffer(link, relay: relay, message: message, index: index, shown: shown) }
    }
    if !apps.isEmpty { appOffer(apps, message: message, index: index, shown: shown) }
  }
  /// The card a `secret_ask` link stands for, read from the saved records by id.
  @ViewBuilder private func secretOffer(
    _ link: ConnectLink, relay: RelayOrchestrator, message: AgentMessage, index: Int, shown: [AgentMessage]
  ) -> some View {
    if let record = relay.desk.secrets.first(where: { $0.id == link.app }) {
      let asked: AgentMessage? = shown[...index].last(where: { $0.role == "you" })
      let words: String? = asked.flatMap { Self.ownWords($0, relay: relay) }
      SecretCard(
        keeper: relay.desk, ask: .record(record),
        isSaved: { desk in desk.secrets.first(where: { $0.id == record.id })?.savedAt != nil },
        save: { _, entry in relay.saveSecret(record, entry) }
      ) { if let words { relay.ask(words) } }
    }
  }
  @ViewBuilder private func appOffer(_ links: [ConnectLink], message: AgentMessage, index: Int, shown: [AgentMessage]) -> some View {
    if links.count == 1, let link = links.first, let relay {
      let asked: AgentMessage? = shown[...index].last(where: { $0.role == "you" })
      let words: String? = asked.flatMap { Self.ownWords($0, relay: relay) }
      let author: RelayProfile? = message.from.flatMap { id in profiles.first(where: { $0.id == id }) }
      let who: String = author?.name ?? face?.name ?? "Brok"
      if link.kind == .key, let account = HostedAccount.forKey(link) {
        SecretCard(
          keeper: account, ask: .place(link, assistant: who), isSaved: { $0.hasKey },
          save: { account, entry in account.save(entry.key) ? nil : account.status ?? "Keychain did not save the key." }
        ) { if let words { relay.ask(words) } }
      } else if link.kind == .mcp, let connector = ConnectorCatalog.byID(link.app) {
        // One click: sign in in the browser, then the person's words go on once.
        OneClickConnectPill(connector: connector) { if let words { relay.ask(words) } }
      } else {
        // Board 13: the pill first ("{App} is not connected yet." and Connect {App}), then the steps.
        ConnectChatCard(link: link, card: message.id + ":" + link.app, assistant: who, pill: true) {
          if let words { relay.ask(words) }
        }
      }
    } else if let chipSend {
      ConnectChips(links: links, ask: chipSend)
    }
  }
  /// The words a connect card may send again as the person's message: the turn's words the host
  /// recorded as the person's own (`personWords`), never a paired app's request, a routine's or a
  /// link's prompt, or a prompt Brok wrote to itself. nil when they are not the person's.
  @MainActor static func ownWords(_ asked: AgentMessage, relay: RelayOrchestrator) -> String? {
    let text: String = asked.text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, !RelayProactive.isOwnPrompt(asked.text), RelayAutomatic.kind(of: asked.text) == nil,
      asked.notice != true, asked.from == nil else { return nil }
    guard let typed = relay.personWords?.trimmingCharacters(in: .whitespacesAndNewlines), typed == text else { return nil }
    return text
  }

  /// A reply's pieces, a new bubble for each short paragraph. The newest reply is one paced view
  /// through its turn's end, so words not shown yet finish their reveal when the turn ends
  /// instead of landing at once; one already whole starts whole. An older reply is drawn whole.
  @ViewBuilder private func replyPieces<Row: View>(
    _ message: AgentMessage, text: String, newest: Bool, spacing: CGFloat = AssistantMetrics.bubbleGap,
    @ViewBuilder row: @escaping (ChatBubbles.Piece, Bool) -> Row
  ) -> some View {
    let streaming: Bool = working && newest
    let at = messages.firstIndex(where: { $0.id == message.id }) ?? messages.count
    let ordered = ChatBubbles.ordered(text, replies: AgentMessage.burst(before: at, in: messages).count, streaming: streaming)
    if newest {
      PacedReplyPieces(text: ordered, streaming: streaming, spacing: spacing, row: row)
    } else {
      ReplyPieces(text: ordered, spacing: spacing, row: row)
    }
  }
  /// One piece: the message it answers, when it says, over its words.
  private func pieceBody(_ piece: ChatBubbles.Piece, _ message: AgentMessage, metrics: MessageMetrics = .bubble) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      if let answered = quoted(piece, in: message) { ReplyQuote(text: answered.text) }
      pieceWords(piece, message, metrics: metrics)
    }
  }
  /// One piece's words at the bubble sizes (14 on 20-point lines, headings 16 and 13, code in
  /// Geist Mono 12).
  private func pieceWords(_ piece: ChatBubbles.Piece, _ message: AgentMessage, metrics: MessageMetrics = .bubble) -> some View {
    // The whole reply's citations, so a marker finds a source list that landed in another piece.
    MessageContent(text: piece.text, read: message.read, cited: messageCachedCitations(message.text))
      .environment(\.messageMetrics, metrics)
      .environment(\.messageSelectionPrefix, [order(message), piece.id])
  }
}
