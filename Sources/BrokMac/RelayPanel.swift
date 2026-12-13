import AVFoundation
import AppKit
import Combine
import BrokKit
import Speech
import SwiftUI
import UniformTypeIdentifiers

/// Runs `action` after the draft changes, as `.onChange` would, without redrawing the view it
/// is on: only this modifier follows the draft.
struct OnDraftChange: ViewModifier {
  @ObservedObject var draft: ComposerDraft
  let action: () -> Void
  func body(content: Content) -> some View {
    content.onChange(of: draft.text) { action() }
  }
}

struct RelayPanelView: View {
  @ObservedObject var relay: RelayOrchestrator
  @ObservedObject var agent: AgentModel
  @ObservedObject var hub: AgentHub
  let controller: RelayController
  @ObservedObject private var appearance = AppearanceController.shared
  @ObservedObject var dictation: Dictation
  @ObservedObject private var voiceInput: RelayController
  /// The draft lives in the window's Brok surface, so full and beside share it.
  @ObservedObject var surface = BrokSurface.main
  @ObservedObject private var placement = BrokSurface.main.placement
  @ObservedObject private var network = NetworkMonitor.shared
  /// The status reads the run ledger (a task waiting on you), which loads after launch.
  @ObservedObject private var tray = BrokTray.shared
  /// The tab the next message carries (in the window only; never in the ⌥Space bar).
  @ObservedObject var pageChip = BrokPageChip.shared
  /// The @ picker and the To chip (in the window only).
  @ObservedObject var mentions = AssistantMentions.shared
  @ObservedObject var chatSetup = BrokChatSetup.shared
  @ObservedObject private var connection = BrokConnect.shared
  /// The newest waiting card's primary button, for ⌘Return in an empty bar.
  @ObservedObject var cardKeys = ChatCardKeys.shared
  @ObservedObject private var browser: BrowserModel
  @State private var showActivity = false
  @State private var showNeedsYouQueue = false
  /// + › Teach a Skill…: the skill sheet with an empty draft.
  @State var teachingSkill = false
  /// ⇧⌘L: the Library view, over the chat.
  @State private var showingLibrary = false
  @State var composerFrame = CGRect.zero
  /// The person's sends, counted so each returns the chat to its end once.
  @State var sent = 0
  @FocusState var focused: Bool
  /// The approval the brief's Go to card asked the dock for.
  @State private var dockRequest: UUID?
  /// A key caught in the draft (`ComposerGuard`). The key stays only here until the next send.
  @State var caught: CaughtKey?
  enum CaughtKey {
    /// The note under the box.
    case note(String)
    /// The secure card the note opened.
    case card(String)
  }
  @AppStorage(RelayController.speakKey) var speak = false
  @AppStorage(RelayOrchestrator.hologramKey) private var hologram = RelayOrchestrator.hologramDefault
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.brokReducedEffects) private var previewReducedEffects
  var reduceMotion: Bool { systemReduceMotion || previewReducedEffects }
  /// The side panel's height: the hero shows beside only in a column at least 760 points tall.
  @State private var height: CGFloat = 0
  /// Where this chat sits: `.full` in the main body (a centred column, the content card's header
  /// above it), `.side` in the window's right column, `.floating` in the preview panel.
  enum Style { case full, side, floating }
  let style: Style
  /// In the window (full or beside) rather than the floating panel: fills its space, no glass.
  var docked: Bool { style != .floating }
  static let showActivity = Notification.Name("BrokShowActivity")
  init(relay: RelayOrchestrator, agent: AgentModel, controller: RelayController, style: Style = .floating) {
    self.style = style
    self.relay = relay
    self.agent = agent
    browser = relay.browser
    hub = agent.hub
    self.controller = controller
    dictation = controller.dictation
    voiceInput = controller
  }
  var p: Palette { appearance.palette }

  /// Brok full: the chat in a centred column up to the composer's width.
  private var full: Bool { style == .full }
  /// Brok beside a tab.
  var side: Bool { style == .side }
  /// The hologram above the chat. Full: the hero while Brok opens the conversation, the
  /// strip while chatting. Beside: the hero over an empty chat only, when no connect card shows
  /// and the column is at least 760 points tall; never a strip while chatting. The floating
  /// panel keeps its own.
  private var showsStage: Bool {
    // The conversation is the whole view in the window: Brok's face is on the sidebar's rail,
    // so neither full nor beside draws a hologram over the chat. The ⌥Space bar keeps its own.
    false
  }
  /// A chat with one assistant, full: its picture and name at the top, as with a contact.
  private var chatTopShowing: Bool { full && BrokChatTop.shows(relay: relay) }
  private var emptyChat: Bool { relay.run == nil && relay.transcript.isEmpty && relay.outgoingHere == nil }
  /// An empty chat with nothing of yours in it: Brok's welcome and the hero. A held
  /// message is yours, so the chat reads as under way.
  private var heroChat: Bool { emptyChat && relay.heldHere.isEmpty }
  /// This chat's task cards, oldest first, each with the message that started its turn (in the
  /// window only).
  private var taskCards: [RelayTaskCardSlot] {
    guard docked else { return [] }
    // A task whose chat was deleted has no card (older state may still list it).
    return relay.state.children.filter { $0.chatID == relay.threadID && BrokTray.shared.exists($0.threadID, agent: agent) }
      .map { RelayTaskCardSlot(after: $0.messageID ?? "", threadID: $0.threadID) }
  }
  /// Who this chat's assistant can hand work to (members of a shared team), in the window only.
  private var handoffTargets: [(id: String, name: String)] {
    guard docked, let active = relay.team.active else { return [] }
    return relay.team.handoffTargets(from: active.id).map { ($0.id, $0.name) }
  }
  /// Ask Writer to Continue: the person-started card with the message's words.
  private var handOff: ((String, String) -> Void)? {
    docked ? { relay.requestHandoff(to: $0, task: $1) } : nil
  }
  /// The team chat's speaker line: the active assistant, while a team is active and it answers for it.
  var speaker: RelayProfile? {
    guard let group = relay.activeTeam, let active = relay.team.active, relay.responder(of: group) == active.id else { return nil }
    return active
  }
  /// Every assistant's state, for the @ picker's rows.
  var assistantStates: [String: BrokStatus] {
    Dictionary(uniqueKeysWithValues: relay.team.profiles.map {
      ($0.id, relay.assistantStatus($0.id, hub: hub, online: BrokSurface.online(network.online),
                                    connected: BrokSurface.connected(agent), unread: surface.unread))
    })
  }
  /// The title of a card that waits for the person in this chat: the plan card's step asks first.
  private var askingHere: String? {
    relay.approvals.first { $0.threadID == relay.threadID }?.title
  }
  /// The other assistants that work for this chat now (a hand-off asked here that runs), for
  /// their typing rows.
  private var busyHelpers: [(id: String, profile: RelayProfile?, name: String, startedAt: Date?)] {
    let running = relay.handoffLedger.records.filter { $0.state == .running && $0.askedIn == relay.threadID }
    var seen = Set<String>()
    return running.compactMap { record in
      guard seen.insert(record.to).inserted else { return nil }
      let profile: RelayProfile? = relay.team.profiles.first { $0.id == record.to }
      return (id: record.to, profile: profile, name: relay.profileName(record.to), startedAt: record.startedAt)
    }
  }
  private func taskCard(_ id: String, first: Bool) -> AnyView {
    AnyView(VStack(alignment: .leading, spacing: 12) {
      BrokTaskCard(threadID: id, browser: relay.browser, agent: agent)
      if first { BrokNotifyCard() }
    })
  }

  // MARK: the chat's parts (each its own small view builder, so each type-checks alone)

  /// Full: the content card's header row is Brok's (ReferenceShell). Beside: the same header
  /// in the panel's first row. The floating panel: its own header.
  @ViewBuilder private var panelHeader: some View {
    if side, let controller = BrokSurface.controller {
      BrokFullHeader(relay: relay, agent: agent, controller: controller, style: .side)
        .padding(.leading, 16).padding(.trailing, 10).frame(height: 44)
      Rectangle().fill(p.line).frame(height: 1)
    } else if !full {
      header
      Rectangle().fill(p.line).frame(height: 1)
    }
  }
  /// The scrolling column: the empty chat's top, who the chat is with, the conversation, the
  /// setup cards, what waits under it, the cards that wait for the person, and the end marker the
  /// scroll follows. Spaced by turn: everything in it sits close, and `ChatTurns` puts the room
  /// above each later turn. What follows the conversation belongs to its newest turn.
  private func chatColumn(_ proxy: ScrollViewProxy) -> some View {
    VStack(alignment: .leading, spacing: AssistantMetrics.turnInnerGap) {
      emptyTop
      contactHeader
      conversation(chatShared(proxy))
      setupCards
      underConversation
      waitingCards
      Color.clear.frame(maxWidth: .infinity).frame(height: 2).brokHintAnchor(.checkIns)
    }
    .padding(16).frame(maxWidth: full ? AssistantMetrics.column + 32 : .infinity).frame(maxWidth: .infinity)
    // The person's bubbles wear the avatar's tint; a team chat has no one avatar, so keeps the wash.
    .environment(\.personBubbleTint, p.assistantTint(relay.team.active?.colour))
  }
  /// The window draws no hologram over the chat: Brok's face is on the sidebar's rail.
  @ViewBuilder private var emptyTop: some View {
    // The face of a chat that runs elsewhere (QuickBarFace.swift); nothing at rest.
    if docked && heroChat { QuickBarFace(relay: relay, place: .chat) }
  }
  /// Who this chat is with, over its first message. The time lines in the chat say when. Not over a
  /// team's chat, whose messages say who wrote them.
  @ViewBuilder private var contactHeader: some View {
    if docked, relay.activeTeam == nil, !emptyChat {
      BrokChatContactHeader(
        // The row above already names the chat (its chat top or its name pill), so no second name here.
        profile: relay.team.active, name: nil, orb: false, size: full ? 72 : 52)
        .padding(.bottom, AssistantMetrics.turnGap - AssistantMetrics.turnInnerGap)
    }
  }
  /// What every message list in this chat shares (`RelayChatShared`).
  private func chatShared(_ proxy: ScrollViewProxy) -> RelayChatShared {
    let reduce: Bool = reduceMotion
    // The brief's Go to card: the dock pages to its approvals; a team card sits below, in this scroll view.
    let inDock: Set<UUID> = Set(relay.approvals.filter { DecisionAsk.docks($0) }.map(\.id))
    let goToCard: (UUID) -> Void = { id in
      if inDock.contains(id) {
        dockRequest = id
        withAnimation(reduce ? nil : .easeInOut(duration: 0.25)) { proxy.scrollTo("end", anchor: .bottom) }
        return
      }
      withAnimation(reduce ? nil : .easeInOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .center) }
    }
    // Edit and rerun on the user's messages; not while the turn is being handed over.
    let edit: ((String, String) -> String?)? = relay.sending ? nil : { relay.rerun($0, text: $1) }
    // Tasks this chat started: each card stays in the chat for good, after the turn that started
    // it. The first one carries the notification question while macOS has not been asked.
    return RelayChatShared(
      cards: taskCards, goToCard: goToCard, openCards: Set(relay.approvals.map(\.id)), edit: edit,
      face: relay.team.active, profiles: relay.team.profiles)
  }
  /// The newest turn (live, or ended with its run still in memory), the welcome, or the messages.
  /// One branch holds the welcome for both "no AI app" and the first launch, so it keeps its
  /// place when the sign-in ends and an AI app is ready: the picker opens, and the pick's "Done."
  /// and its chips stay. While first-time setup runs in the chat (BrokChatSetupCard, in
  /// `setupCards`), it leads and the welcome waits.
  @ViewBuilder private func conversation(_ shared: RelayChatShared) -> some View {
    if let run = relay.run ?? settledRun {
      turnTranscript(run, shared)
    } else if needsAgent || showsWelcome {
      if needsAgent, !relay.transcript.isEmpty { earlierMessages(shared) }
      // A held message brings its own connect card (`HeldBubbles`): one picker, not two.
      if !chatSetup.isActive(in: relay), relay.heldHere.isEmpty {
        WelcomeFlowView(relay: relay, firstMessage: relay.transcript.isEmpty && WelcomeMoment.greets(in: relay.threadID),
                        ask: { ask($0) })
      }
    } else if relay.outgoingHere != nil || !(relay.transcript.isEmpty && !relay.heldHere.isEmpty) {
      // (Only a held message: no greeting or examples above it.)
      chatMessages(shared)
    }
  }
  /// The turn that ended, while its run is still in memory: the chat keeps drawing from that run,
  /// so the end of a turn changes values in the one list and rebuilds nothing. The reply finishes
  /// its paced reveal, and the trail keeps the fold the person chose.
  private var settledRun: AgentRun? {
    guard !needsAgent, !showsWelcome, let run = hub.latest(for: relay.threadID), !run.transcript.isEmpty else { return nil }
    return run
  }
  private func turnTranscript(_ run: AgentRun, _ shared: RelayChatShared) -> some View {
    // What a reply offers once its turn has ended; none of it while the turn runs.
    let ended: Bool = !run.isActive
    return RelayTranscript(
      run: run, answered: relay.answered, p: p, cards: shared.cards, card: taskCard, brief: relay.briefCard,
      goToCard: shared.goToCard, openCards: shared.openCards, edit: shared.edit,
      handoffTargets: handoffTargets, handOff: handOff, speaker: speaker,
      face: shared.face, profiles: shared.profiles, relay: relay, asking: askingHere,
      outgoing: relay.outgoingHere, waiting: relay.waitsOnPerson(in: run.spec.threadID),
      undoCondense: ended ? { relay.agent.undoCondense($0, in: relay.threadID) } : nil,
      chipSend: ended ? { ask($0) } : nil, retry: ended ? retryLast : nil,
      again: ended ? retryNewest(run) : nil, speak: ended ? { _ = controller.speak($0) } : nil)
  }
  /// The chat's messages above the welcome while no AI app can think.
  private func earlierMessages(_ shared: RelayChatShared) -> some View {
    RelayMessages(messages: relay.transcript, working: false, phase: nil, p: p, answered: relay.answered,
                  showsTitle: !full, cards: shared.cards, card: taskCard, brief: relay.briefCard,
                  goToCard: shared.goToCard, openCards: shared.openCards,
                  undoCondense: { relay.agent.undoCondense($0, in: relay.threadID) }, edit: shared.edit,
                  face: shared.face, profiles: shared.profiles, relay: relay)
  }
  /// The saved messages of a chat with no run in memory. From the press of Send until the run
  /// exists, the person's words and a bare trail follow them (`RelayOrchestrator.outgoing`).
  private func chatMessages(_ shared: RelayChatShared) -> some View {
    let examples: Bool = relay.heldHere.isEmpty
    let suggest: ((String) -> Void)? = examples ? { ask($0) } : nil
    let outgoing: RelayOrchestrator.Outgoing? = relay.outgoingHere
    let messages: [AgentMessage] = relay.transcript + (outgoing?.messages ?? [])
    let ideas: [BrokIdea] = messages.isEmpty ? BrokIdeas.forNewChat() : []
    return RelayMessages(
      messages: messages, working: outgoing != nil, phase: nil, p: p, answered: relay.answered,
      suggest: suggest, ideas: ideas, showsTitle: !full, greets: style == .side,
      aboutPage: side && pageChip.slot.page != nil,
      cards: shared.cards, card: taskCard, brief: relay.briefCard,
      goToCard: shared.goToCard, openCards: shared.openCards,
      undoCondense: { relay.agent.undoCondense($0, in: relay.threadID) }, edit: shared.edit,
      handoffTargets: handoffTargets, handOff: handOff, speaker: speaker,
      face: shared.face, profiles: shared.profiles, relay: relay,
      trail: outgoing.map {
        AnyView(ThinkingTrail(steps: [], startedAt: $0.at, attempt: relay.tryNumber(in: relay.threadID), stop: { relay.stopReply() }))
      },
      chipSend: { ask($0) }, retry: retryLast, speak: { _ = controller.speak($0) }, job: activeJob)
  }
  /// Under the conversation: Brok saying hello, first-time setup in the chat, and the setup
  /// cards Brok offered (setup_offer).
  @ViewBuilder private var setupCards: some View {
    if docked && !chatSetup.isActive(in: relay) && relay.welcoming && relay.transcript.isEmpty {
      HStack(spacing: 8) {
        ProgressView().controlSize(.small).accessibilityHidden(true)
        Text("\(relay.team.activeName) is saying hello…").font(AssistantType.meta).foregroundStyle(p.secondary)
        Spacer(minLength: 0)
        Button("Stop") { relay.cancelWelcome(suppress: true) }.buttonStyle(QuietButton())
      }.accessibilityElement(children: .contain)
    }
    if docked && chatSetup.isActive(in: relay) {
      BrokChatSetupCard(relay: relay, offeredIn: relay.threadID)
        .id(relay.threadID + ":" + String(describing: chatSetup.state.phase))
    }
    ForEach(relay.setupOffersHere, id: \.rawValue) { topic in
      BrokSetupCard(topic: topic, offeredIn: relay.threadID, relay: relay, controller: controller)
        .id(relay.threadID + ":" + topic.rawValue)
    }
  }
  /// Under the conversation: queued messages, other assistants at work, connect cards, held
  /// messages, the Stop line, hand-offs, what the microphone hears, and the activity list.
  @ViewBuilder private var underConversation: some View {
    ResearchCards(research: relay.research, thread: relay.threadID)
    // Messages written while it replies: at 60%, with Queued, Send now, Edit and Remove.
    QueuedBubbles(relay: relay)
    // Every other assistant that works for this chat now: the dots, "Asking …".
    ForEach(busyHelpers, id: \.id) { helper in
      TypingRow(name: helper.name, profile: helper.profile,
                since: helper.startedAt,
                announceKey: "\(helper.id):\(relay.threadID):\(relay.transcript.last?.id ?? "")",
                stop: { relay.stopSeats(askedIn: relay.threadID, to: helper.id) })
    }
    // Under the reply: a card for each connection the message needed and did not have.
    if let connect = relay.connectCardsHere {
      ForEach(connect.needs, id: \.self) { need in
        if let link = Self.composioLink(need) {
          ConnectChatCard(link: link, card: relay.threadID + ":" + link.app, assistant: relay.team.activeName) {
            relay.continueAfterConnect()
          }
        } else if case .aiApp = need {
          // The AI app is missing or signed out (board 19): the card follows the app the next
          // turn uses (another one picked from the card counts), and the message goes once it can
          // answer.
          AIAppConnectCard(provider: relay.assistantEngine(relay.team.active).provider, agent: relay.agent,
                           assistant: relay.team.activeID) {
            relay.continueAfterConnect()
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        } else if case .aiKey(_, let model, let failure) = need {
          OpenCodeKeyCard(failure: failure, model: model, assistant: relay.team.activeName) {
            relay.continueAfterConnect()
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        } else {
          ConnectNeedCard(need: need, words: connect.request.message.text, relay: relay)
        }
      }
    }
    // Messages held until an AI app connects or the network is back.
    HeldBubbles(relay: relay)
    if let notice = relay.stopNotice { BrokStopNoticeRow(notice: notice, relay: relay, retry: settledRun.flatMap(retryNewest)) }
    // Tasks this assistant handed to another: their status lines and result cards.
    HandoffRows(relay: relay)
    if let failover = relay.limitFailovers.rows.first(where: { $0.profileID == relay.team.activeID }) {
      LimitFailoverPill(
        failedName: Provider(rawValue: failover.from.provider).name,
        activeName: Provider(rawValue: failover.to.provider).name,
        resetDuration: relay.limitFailoverResetDuration(for: relay.team.activeID),
        attempts: relay.limitFailoverAttemptChain(for: relay.team.activeID)
      )
    }
    // A Mac tool met Accessibility off: the chat's one card, then its line until the chat carries on.
    if let wait = relay.macAccess.state(in: relay.threadID) { MacAccessCard(state: wait) }
    // What a hold heard so far. The mic itself shows that it listens; no "Listening…" bubble.
    if !voiceInput.heard.isEmpty { heardBubble }
    if showActivity { activityList }
  }
  private var heardBubble: some View {
    HStack {
      Spacer(minLength: 80)
      Text(voiceInput.heard)
        .foregroundStyle(p.ink)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(p.bubble, in: RoundedRectangle(cornerRadius: UIStyle.bubbleRadius))
    }
  }
  /// What waits for the person at the foot of the chat: due reminders, missed runs, the reminder's line, consent,
  /// secure cards, a proposed team or hand-off, approvals and other apps' questions (`DecisionDock`), Brok's own
  /// questions (`QuestionFormCard`), and the failure line. Nothing that asks waits above the composer.
  @ViewBuilder private var waitingCards: some View {
    ForEach(relay.dueReminders, id: \.id) { reminder in reminderCard(reminder) }
    ForEach(relay.missedRuns) { missed in MissedRunCard(missed: missed, relay: relay) }
    if let notice = relay.reminderNotice { ReminderNoticeCard(notice: notice, relay: relay, p: p) }
    if relay.consentWaiting { RelayConsentCard(relay: relay, p: p) }
    SecureCardStack(cards: relay.browser.secureCards)
    TakeoverCardStack(cards: relay.browser.takeoverCards)
    ForEach(Array(relay.approvals.enumerated()), id: \.element.id) { index, approval in
      // In a call the current card shows in the call view, with how to answer it by voice.
      if !(controller.callMode && index == 0), !DecisionAsk.docks(approval) {
        // A proposed team gets its own card (ApprovalCardSlot).
        ApprovalCardSlot(
          approval: approval, relay: relay, controller: controller, p: p,
          showLevels: index == 0 && RelayOrchestrator.previewLevelsPopover)
        .id(approval.id)
      }
    }
    // Approvals and other apps' questions, one card at a time (`DecisionDock`) when not shown above composer.
    if DecisionCardItem.items(from: relay).isEmpty {
      DecisionDock(relay: relay, controller: controller, skipsFirstApproval: controller.callMode, request: $dockRequest) {
        focused = true
      }
    }
    // Sessions in other apps waiting on the person, while they wait, in the chat their texts go to.
    if let main = relay.team.main, relay.existingThread(of: main.id) == relay.threadID {
      WaitingSessionsRow(agent: relay.agent)
    }
    if DecisionCardItem.items(from: relay).isEmpty {
      ForEach(relay.questionForms) { form in
        QuestionFormCard(form: form, relay: relay, p: p).id(form.id)
          .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
      }
    }
    if let error = relay.lastError {
      TurnFailureLine(words: error, attempt: relay.tryNumber(in: relay.threadID), retry: retryLast)
    }
  }
  /// Above the composer: active/recent relay swarm status, the Inbox trigger, the multi-option
  /// Decision Card when decisions wait, and Brok's own task in a Mac app.
  @ViewBuilder private var aboveComposer: some View {
    DeviceConnectCardSlot(threadID: relay.threadID)
    RelaySwarmStatusStrip(relay: relay, showInbox: $showNeedsYouQueue)
    // Same column as the message bar below it (both pad 16 inside it), so the card and the bar
    // share one width in full; floating and beside already span the same panel.
    DecisionCardView(relay: relay) { focused = true }.modifier(FullComposerCard(full: full, p: p))
    // Brok's own task working in a Mac app in the background, with Stop.
    MacBackgroundLine(thread: relay.threadID, full: full)
    // One bar, with no rule above it in the window (full or beside); the floating panel keeps
    // its hairline over the composer.
    if !docked { Rectangle().fill(p.line).frame(height: 1) }
  }

  /// Keep the transcript layout separate from lifecycle observers so SwiftUI's concrete view
  /// type stays small enough to check as setup adds more observable state.
  private var panelContent: some View {
    HStack(spacing: 0) {
      VStack(spacing: 0) {
        panelHeader
        if showsStage { stage.transition(reduceMotion ? .identity : .opacity) }
        RelayChatScroll(thread: relay.threadID, sent: sent, reduce: reduceMotion, column: chatColumn)
          // A message scrolling under the header fades out.
          .overlay(alignment: .top) {
            if chatTopShowing {
              LinearGradient(colors: [p.background, p.background.opacity(0)], startPoint: .top, endPoint: .bottom)
                .frame(height: 28).allowsHitTesting(false)
            }
          }
        aboveComposer
        Group {
          // Only the composer follows the draft: a keystroke never redraws the chat above it.
          if controller.callMode { CallView(controller: controller, relay: relay, p: p) } else {
            Observing(surface.composerDraft) { composer }
              .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { composerFrame = $0 }
          }
        }.modifier(FullComposerCard(full: full, p: p))
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)

      if showNeedsYouQueue {
        NeedsYouQueueView(relay: relay, takeoverCards: relay.browser.takeoverCards) {
          withAnimation(reduceMotion ? nil : AffectMotion.move) {
            showNeedsYouQueue = false
          }
        }
        .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
      }
    }
    .animation(reduceMotion ? nil : AffectMotion.move, value: showNeedsYouQueue)
    .frame(
      width: docked ? nil : (showNeedsYouQueue ? 936 : 640),
      height: docked ? nil : RelayController.panelHeight(hologram: false)
    )
    .frame(maxWidth: docked ? .infinity : nil, maxHeight: docked ? .infinity : nil)
    .modifier(PanelSurface(docked: docked))
    .background {
      if side, browser.section == ShellSection.browser, let tab = browser.active {
        GuideBesideRender(tab: tab)
      }
    }
  }

  private var panelStateChanges: some View {
    panelContent
    .modifier(OnDraftChange(draft: surface.composerDraft) {
      if docked { HintCenter.shared.recordInteraction() }
      if surface.draft.isEmpty { welcomeIfVisible() } else if docked { relay.cancelWelcome() }
    })
    .onChange(of: relay.threadID) { welcomeIfVisible() }
    .onChange(of: relay.working) { if !relay.working { welcomeIfVisible() } }
    .onChange(of: relay.heldHere.count) { welcomeIfVisible() }
    .onChange(of: needsAgent) { welcomeIfVisible() }
    .onChange(of: network.online) { welcomeIfVisible() }
    .onChange(of: surface.view) { welcomeIfVisible() }
    .onChange(of: placement.place) { welcomeIfVisible() }
  }

  private var panelSetupEvents: some View {
    panelStateChanges
    .onChange(of: browser.showSettings) { welcomeIfVisible() }
    .onChange(of: browser.showMarketplace) { welcomeIfVisible() }
    .onChange(of: chatSetup.state) { welcomeIfVisible() }
    .onChange(of: connection.flow) {
      if docked { chatSetup.connectionChanged(relay) }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      welcomeIfVisible()
    }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
      welcomeIfVisible()
    }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndSheetNotification)) { _ in
      welcomeIfVisible()
    }
    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if side { height = $0 } }
  }

  var body: some View {
    panelSetupEvents
    .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: showsStage)
    .environment(\.palette, p)
    .foregroundStyle(p.ink)
    .tint(p.solid)
    .onReceive(NotificationCenter.default.publisher(for: RelayWindow.focus)) { _ in if !docked { focused = true } }
    .onReceive(NotificationCenter.default.publisher(for: BrokSurface.focus)) { _ in if docked { focused = true } }
    .onReceive(NotificationCenter.default.publisher(for: Self.showActivity)) { _ in if docked { showActivity.toggle() } }
    .onReceive(NotificationCenter.default.publisher(for: AssistantLibraryView.show)) { _ in
      guard docked else { return }
      AssistantLibraryView.pending = false
      showingLibrary = true
    }
    .sheet(isPresented: $showingLibrary) {
      AssistantLibraryView(relay: relay) { showingLibrary = false }.environment(\.palette, p)
    }
    .onChange(of: relay.threadID) { _, _ in
      if docked { RelayController.markRead() }
    }
    .onAppear {
      focused = true
      if docked {
        RelayController.columnCount += 1
        RelayController.markRead()
        // ⇧⌘L brought this chat on screen: the Library opens over it now.
        if AssistantLibraryView.pending {
          AssistantLibraryView.pending = false
          showingLibrary = true
        }
        BrokSetupCard.seedPreview(in: relay)
        welcomeIfVisible()
      }
    }
    .onDisappear {
      guard docked else { return }
      RelayController.columnCount = max(0, RelayController.columnCount - 1)
      // A full/beside switch mounts another view of this same chat. Only cancel when no chat
      // remains on screen after the layout has settled.
      DispatchQueue.main.async {
        if RelayController.columnCount == 0 { relay.cancelWelcome() }
      }
      // A task panel, a narrow window, ×, or ⌘J took the column: its cards must not wait unseen.
      RelayController.reviewCardsSoon(relay)
    }
  }

  // MARK: the hologram

  /// Only the hologram, on nothing: large over a new chat, a strip while chatting (full only). In
  /// the window it is capped at 340 points wide (the stage never grows past 340×170), and full
  /// and beside share the surface's one engine.
  private var stage: some View {
    let hero = heroChat
    let stageHeight: CGFloat = hero ? (docked ? 170 : 190) : (docked ? 84 : 96)
    return BrokStageView(
      state: avatarState, look: relay.look, jobs: avatarJobs, controller: controller,
      paused: docked && voiceInput.panelShown, engine: docked ? surface.engine : nil, onTap: toggleMic)
      .frame(maxWidth: docked ? 340 : .infinity)
      .frame(height: stageHeight)
      .frame(maxWidth: .infinity)
      .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: hero)
      .transaction { if reduceMotion { $0.animation = nil } }
  }
  /// Opening a chat starts a welcome, never a synthetic message from the person. Readiness
  /// changes retry only while this chat is visible; the orchestrator owns deduplication.
  private func welcomeIfVisible() {
    guard docked else { return }
    // The shell publishes placement and closes setup sheets on this same run-loop turn.
    DispatchQueue.main.async {
      guard surface.chatShowing, NSApp.isActive || BrokChatSetup.preview else { return }
      chatSetup.beginIfNeeded(relay)
      // First-time setup, or the first launch's welcome (WelcomeFlowView), already greets: one
      // greeting, not two.
      if chatSetup.isActive(in: relay) || showsWelcome { relay.cancelWelcome() }
      else { relay.welcomeIfNeeded() }
    }
  }
  /// The first launch: Brok's own empty chat, before any AI app was picked here, and the chat
  /// where the pick just happened, so "Done. I think with {Model} now." and its chips stay.
  private var showsWelcome: Bool {
    docked && heroChat && relay.team.activeID == relay.team.main?.id && WelcomeMoment.greets(in: relay.threadID)
  }
  /// The active assistant's job, for its empty chat: Brok is the chief of staff.
  private var activeJob: String {
    guard let active = relay.team.active, active.id != relay.team.main?.id else { return "Your chief of staff" }
    return AssistantRoster.job(of: active) ?? active.label ?? "Ask in your own words."
  }
  /// A Composio app with no ready account: its connect card in the chat; every other need keeps
  /// its own card.
  static func composioLink(_ need: ConnectNeed) -> ConnectLink? {
    switch need {
    case .app(let slug): return ConnectLink(app: slug, kind: .composio)
    default: return nil
    }
  }
  /// What the hologram shows, the most pressing first.
  private var avatarState: RelayLook.State {
    Self.avatarState(relay: relay, listening: dictation.recording, speaking: voiceInput.speaking)
  }
  static func avatarState(relay: RelayOrchestrator, listening: Bool, speaking: Bool) -> RelayLook.State {
    RelayLook.State.current(
      paused: relay.state.paused, needsUser: !relay.approvals.isEmpty || relay.consentWaiting || !relay.dueReminders.isEmpty
        || !relay.missedRuns.isEmpty,
      listening: listening, speaking: speaking, thinking: relay.working || relay.welcoming,
      failed: relay.lastError != nil, jobs: relay.childRuns.filter(\.isActive).count)
  }
  private var avatarJobs: [BrokStageJob] { Self.avatarJobs(relay: relay) }
  /// Delegated runs as satellites: running ones, and ones that just finished.
  static func avatarJobs(relay: RelayOrchestrator) -> [BrokStageJob] {
    relay.childRuns.filter { $0.isActive || $0.record.endedAt.map { Date().timeIntervalSince($0) < 6 } == true }.prefix(8).map {
      BrokStageJob(id: $0.spec.threadID, state: $0.isActive ? "running" : $0.record.outcome == .done ? "done" : "failed")
    }
  }
  /// Tapping the hologram is the microphone button.
  func toggleMic() {
    // A click while the microphone is still opening cancels it, as a click while it listens does.
    if dictation.recording || dictation.starting {
      dictation.stop()
    } else {
      let before = surface.draft
      dictation.start { text in surface.draft = before.isEmpty ? text : before + " " + text }
    }
    NotificationCenter.default.post(name: docked ? BrokSurface.focus : RelayWindow.focus, object: nil)
  }

  /// What Brok is doing in a few words: the same status as the row, the band tab and Brok
  /// full's header (BrokStatus, most pressing first). The same status, longest first. A narrow
  /// column falls back to the shorter words (“Working on 1 thing”, “Working on 1”, then
  /// “Working”), never to a cut-off fragment; when even “Working” has no room the words step
  /// aside for the buttons (the red Stop says it).
  private var brokStatus: BrokStatus {
    BrokSurface.status(relay: relay, agent: agent, hub: hub, online: network.online, unread: false)
  }
  /// The active assistant's own state, which its mark in the header follows (`assistantStatus`);
  /// the words and the amber dot keep Brok's whole state.
  private var activeStatus: BrokStatus {
    relay.assistantStatus(relay.team.activeID, hub: hub, online: BrokSurface.online(network.online),
                          connected: BrokSurface.connected(agent), unread: surface.unread)
  }
  private var statusForms: [String] {
    let status = brokStatus
    if case .working(let jobs) = status {
      return [status.words, "Working on \(jobs)", "Working"]
    }
    return [status.words]
  }

  private var header: some View {
    // The buttons keep their size and never give up width; the status words take what is left.
    // In the narrow column the icons sit edge to edge (their hit areas already leave air around
    // each glyph), so “Working on 1 thing” fits beside Stop, New chat, Call and × at the default
    // width.
    HStack(spacing: 6) {
      HStack(spacing: docked ? 6 : 8) {
        AssistantMark(profile: relay.team.active, size: 14, status: activeStatus)
        Text(verbatim: relay.team.activeName).font(AssistantType.name).lineLimit(1).fixedSize()
        if brokStatus == .needsYou { Circle().fill(p.warning).frame(width: 6, height: 6).accessibilityHidden(true) }
        let forms = statusForms
        ViewThatFits(in: .horizontal) {
          ForEach(forms, id: \.self) { Text($0).lineLimit(1).fixedSize() }
          Color.clear.frame(width: 0, height: 1)
        }.font(UIStyle.meta).foregroundStyle(p.secondary)
          .accessibilityElement().accessibilityLabel(forms[0])
      }.frame(maxWidth: .infinity, alignment: .leading)
      headerButtons.fixedSize().layoutPriority(1)
    }.padding(.leading, 16).padding(.trailing, docked ? 10 : 16).frame(height: 44)
  }

  private var headerButtons: some View {
    HStack(spacing: docked ? 0 : 8) {
      if !docked {
        BrokMenuButton("Change what Brok asks about", help: "Change what Brok asks about") {
          ApprovalLevel.chatChoices.map { level in
            BrokMenuItem.action(level.menuTitle, checked: relay.level == level) {
              controller.setLevel(level)
            }
          }
        } label: {
          Text("Asks before: \(relay.level.title.lowercased())").font(UIStyle.micro).foregroundStyle(p.secondary)
        }
      }
      // Words, not puzzles: the two things people look for, then the quieter ones. The narrow
      // column keeps the words for Stop only; what Brok asks before lives on every approval
      // card, in the menu bar and in Settings there.
      if docked {
        iconButton(showActivity ? "list.bullet.circle.fill" : "list.bullet", "What I did") { showActivity.toggle() }
      } else {
        textButton(showActivity ? "Hide steps" : "What I did") { showActivity.toggle() }
      }
      if !docked { iconButton("macwindow", "Open in the Brok window") { controller.openThread(relay.threadID) } }
      iconButton(showNeedsYouQueue ? "tray.full.fill" : "tray", showNeedsYouQueue ? "Hide Agent Inbox" : "Show Agent Inbox") {
        withAnimation(reduceMotion ? nil : AffectMotion.move) { showNeedsYouQueue.toggle() }
      }
      iconButton(controller.callMode ? "phone.down.fill" : "phone.fill", controller.callMode ? "End the call" : "Call Brok — hold the button to talk, replies are read aloud") { controller.callMode.toggle() }
    }
  }

  /// Why voice input stopped or could not start (permission, no microphone, the one-minute
  /// limit): the mic button alone cannot say it. Hidden while it listens, and until the next
  /// start once dismissed.
  @ViewBuilder var micNoteLine: some View {
    if !dictation.recording, !dictation.starting, let note = dictation.error ?? dictation.endNote {
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        // Each glyph's middle on the first line's middle, not its foot on the baseline.
        InterfaceIcon(systemName: "mic", size: 11).foregroundStyle(p.secondary)
          .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
        Text(note).font(AssistantType.meta).foregroundStyle(dictation.error == nil ? p.secondary : p.warning)
          .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        Button { dictation.clearNotes() } label: {
          InterfaceIcon(systemName: "xmark", size: 9).foregroundStyle(p.secondary)
            .frame(width: 24, height: 24).contentShape(Rectangle())
        }.buttonStyle(AssistantPressStyle()).help("Dismiss").accessibilityLabel("Dismiss")
          .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
      }.accessibilityElement(children: .contain)
    }
  }

  func pastedKeyCard(_ key: String) -> some View {
    SecretCard(
      keeper: relay.desk, ask: .pasted, prefilled: key, isSaved: { _ in false },
      save: { _, entry in relay.savePastedSecret(entry) }, carryOn: {})
  }
  func removeKey() {
    caught = nil
    surface.draft = ComposerGuard.withoutKeys(surface.draft)
  }
  /// The first key goes into the secure card; every key leaves the draft.
  func secureKey() {
    guard case .note(let key) = caught else { return }
    caught = .card(key)
    surface.draft = ComposerGuard.withoutKeys(surface.draft)
  }

  private var activityList: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("What I did").font(UIStyle.metaStrong)
      if relay.activity.isEmpty {
        Text("Nothing yet. Every step Brok and its tasks take shows here.").font(UIStyle.meta).foregroundStyle(p.secondary)
      }
      ForEach(relay.activity.suffix(15).reversed()) { item in
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text(item.at.formatted(date: .omitted, time: .shortened)).font(UIStyle.microMono).foregroundStyle(p.faint)
          Text(item.text).font(UIStyle.meta).fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: 4)
          if item.how != .user {
            Text(item.how.rawValue).font(UIStyle.micro)
              .foregroundStyle(item.how == .refused || item.how == .declined ? p.warning : p.secondary)
          }
        }
      }
    }.padding(12).background(p.card, in: RoundedRectangle(cornerRadius: UIStyle.panelRadius))
  }

  /// No AI app is ready: Brok has nothing to think with yet (never true while startup probe runs).
  var needsAgent: Bool {
    BrokSurface.readiness(agent) == .disconnected
  }
  private func reminderCard(_ reminder: RelayReminder) -> some View {
    HStack(spacing: 8) {
      InterfaceIcon(systemName: "bell", size: 13).foregroundStyle(p.warning)
      Text(reminder.text).fixedSize(horizontal: false, vertical: true)
      Spacer()
      Button("Done") { relay.dueReminders.removeAll { $0.id == reminder.id } }.controlSize(.small)
    }.padding(12).background(p.card, in: RoundedRectangle(cornerRadius: UIStyle.panelRadius))
  }
  /// Run now's help on a missed card, in the chat and the ⌥Space bar (Settings' Run now says the same).
  static func missedHelp(_ relay: RelayOrchestrator) -> String {
    relay.state.paused ? "Brok is stopped. Resume it first."
      : "Runs once now, under the same rules as a timed run: steps still ask."
  }
  /// A scheduled run that did not happen at its time: Run now starts it as Run now in Settings
  /// does (off while Brok is stopped or the run limit is used up); Skip drops it and keeps the
  /// schedule's next run.
  private func textButton(_ label: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(label).font(UIStyle.micro).foregroundStyle(p.secondary).padding(.horizontal, 8).frame(height: 20)
        .background(p.track, in: Capsule())
    }.buttonStyle(AssistantPressStyle())
  }
  /// A 26-point hit area, 24 in the narrow column's header, where the icons sit edge to edge.
  private func iconButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      InterfaceIcon(systemName: symbol, size: 13).foregroundStyle(p.secondary)
        .frame(width: docked ? 24 : 26, height: docked ? 24 : 26)
        .contentShape(Rectangle())
    }.buttonStyle(AssistantPressStyle()).help(label).accessibilityLabel(label)
  }
}

/// The floating panel is glass; the docked column takes the window's card around it.
private struct PanelSurface: ViewModifier {
  let docked: Bool
  @ViewBuilder func body(content: Content) -> some View {
    if docked { content } else { content.darkGlass(16) }
  }
}

/// Relay's live turn: re-renders as its run streams.
/// Where a task card sits in Brok's chat: after the turn that `after` (a message id) started.
struct RelayTaskCardSlot: Equatable {
  let after: String
  let threadID: String
}

/// The ⌥Space panel's hologram on its own window above the panel: no background, over whatever
/// is behind. It holds still while the panel is put away.
struct RelayFloatingHologram: View {
  @ObservedObject var relay: RelayOrchestrator
  @ObservedObject var controller: RelayController
  @ObservedObject var dictation: Dictation
  var body: some View {
    BrokStageView(
      state: RelayPanelView.avatarState(relay: relay, listening: dictation.recording, speaking: controller.speaking),
      look: relay.look, jobs: RelayPanelView.avatarJobs(relay: relay), controller: controller,
      paused: !controller.panelShown, minFps: 60, overOtherApps: true)
  }
}

/// The active assistant's AI app and model, one click from the chat, in its message bar: the
/// inspector's `ModelPill` with `assistant:`, whose popover is `ModelPickerView` for that assistant
/// and whose pick sets its own route. It redraws when the route changes. `compact` draws the logo
/// tile alone.
struct ActiveAssistantModelPill: View {
  @ObservedObject var relay: RelayOrchestrator
  var compact = false
  var headerHeight: CGFloat? = nil
  var quiet = false
  var body: some View {
    let routeKey: String = relay.team.active?.route.map { "\($0.provider):\($0.model)" } ?? "default"
    ModelPill(agent: relay.agent, compact: compact, assistant: (relay.team.activeID, relay.team.activeName), headerHeight: headerHeight,
      quiet: quiet)
      .id(relay.team.activeID + ":" + routeKey)
  }
}

/// A beside tick follows the page actually rendered, even when page sharing is off or its chip
/// was removed. Observing the tab also covers an empty new tab navigating to its first page.
private struct GuideBesideRender: View {
  @ObservedObject var tab: BrowserTab
  var body: some View {
    Color.clear
      .onAppear(perform: record)
      .onChange(of: tab.address) { record() }
  }
  private func record() {
    guard !RunMode.previewing, CurrentPageContext.shareable(tab.address),
      !tab.hiddenFromAgents else { return }
    GuideCenter.shared.record(.besideRendered)
  }
}
