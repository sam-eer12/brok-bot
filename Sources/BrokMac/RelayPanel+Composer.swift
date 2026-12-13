import AVFoundation
import AppKit
import Combine
import BrokKit
import Speech
import SwiftUI
import UniformTypeIdentifiers

// The panel's composer: the message field, its chips and buttons, sending and retrying; the summon
// bar ⌥Space shows; and the full-width composer's card.
extension RelayPanelView {
  var composer: some View {
    VStack(alignment: .leading, spacing: 8) {
      if !surface.attachments.isEmpty || (docked && pageChip.slot != .none) || (docked && mentions.recipientName() != nil) {
        attachmentChips
      }
      if docked { BrokPageChipLine() }
      if docked { BuiltInSetupLine() }
      // Messages that wait for the reply now sit in the chat as queued bubbles (QueuedBubbles).
      micNoteLine
      if let target = surface.replyingTo {
        ReplyBar(target: target) { withAnimation(MessageMotion.reply) { surface.replyingTo = nil } }
          .transition(.move(edge: .bottom).combined(with: .opacity))
      }
      if case .card(let key) = caught { pastedKeyCard(key) }
      composerRow
      if case .note = caught { KeyCaughtNote(remove: removeKey, secure: secureKey) }
    }.padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 18)
      .animation(MessageMotion.reply, value: surface.replyingTo)
      .sheet(isPresented: $teachingSkill) {
        SaveSkillSheet(draft: TaskSkillDraft(name: "", whenToUse: "", steps: "")) { teachingSkill = false }
          .environment(\.palette, p)
      }
      // A document or a picture dropped here rides with the next message (DocumentAttachments.swift).
      .onDrop(of: [.fileURL, .image], isTargeted: nil) { surface.acceptDropped($0) }
      // ⌘V with a copied picture (a screenshot, an image) attaches it; words still paste as words.
      .modifier(PicturePaste(active: focused) { surface.pastePictures() })
  }
  /// The person's newest words when no reply followed them: Send again runs them once more.
  var retryLast: (() -> Void)? {
    guard !relay.working, let last = relay.transcript.last, last.role == "you", !last.text.isEmpty else { return nil }
    return retry(last)
  }
  /// Try again on a turn that failed or was stopped: the person's newest words once more, after
  /// any part of a reply (the rewind takes it). Words Brok or a task wrote are not resent.
  func retryNewest(_ run: AgentRun) -> (() -> Void)? {
    guard !relay.working, [nil, .relay].contains(run.spec.initiator),
      let last = relay.transcript.last(where: { $0.role == "you" }), !last.text.isEmpty,
      RelayAutomatic.kind(of: last.text) == nil
    else { return nil }
    return retry(last)
  }
  /// Sends `asked` again as the next try (`RelayOrchestrator.retrying`).
  private func retry(_ asked: AgentMessage) -> (() -> Void)? {
    if asked.burstIndex != nil {
      // A burst goes again whole, so only while nothing follows it.
      guard relay.transcript.last?.id == asked.id else { return nil }
      return { relay.retrying { relay.retryBurst() } }
    }
    // No editor to hold a refusal here: it goes to the failure line that Send again sits on.
    return {
      relay.retrying {
        guard let refusal = relay.rerun(asked.id, text: asked.text) else { return }
        // The line says its words when it comes. One already up stays silent, so the refusal is said here.
        if relay.lastError != nil { ChatAnnouncement.post(refusal, priority: .high) }
        relay.lastError = refusal
      }
    }
  }
  /// What rides with the next message, as untrusted data; × takes it off.
  private var attachmentChips: some View {
    HStack(spacing: 6) {
      // The To chip first: who the draft's leading "@Name" sends to; × sends to this chat instead.
      if docked, let to = mentions.recipientName() {
        HStack(spacing: 6) {
          if to.team {
            Image(systemName: "person.2").font(.system(size: 11)).foregroundStyle(p.secondary)
          } else {
            AssistantMark(profile: to.profile, size: 12)
          }
          Text("To \(to.name)").font(UIStyle.meta).foregroundStyle(p.ink).lineLimit(1)
          Button { mentions.removeRecipient() } label: {
            InterfaceIcon(systemName: "xmark", size: 9).foregroundStyle(p.secondary).frame(width: 24, height: 24)
              .contentShape(Rectangle())
          }.buttonStyle(AssistantPressStyle()).help("Send to this chat instead").accessibilityLabel("Send to this chat instead")
        }.padding(.leading, 8).frame(height: 24)
          .background(p.card, in: Capsule())
          .accessibilityElement(children: .contain).accessibilityLabel("To \(to.name)")
      }
      // The page chip: the tab this message carries (its title and site).
      if docked { BrokPageChipSlot() }
      ForEach(surface.attachments) { item in
        HStack(spacing: 6) {
          InterfaceIcon(systemName: item.icon, size: 11).foregroundStyle(p.secondary)
          Text(item.title).font(UIStyle.meta).lineLimit(1)
            .accessibilityLabel([item.title, item.note].compactMap { $0 }.joined(separator: ". "))
          if let suffix = item.suffix {
            Text("· " + suffix).font(UIStyle.meta).foregroundStyle(p.secondary).lineLimit(1).fixedSize()
              .accessibilityHidden(true)
          }
          Button { surface.detach(item.id) } label: {
            InterfaceIcon(systemName: "xmark", size: 9).foregroundStyle(p.secondary).frame(width: 24, height: 24)
              .contentShape(Rectangle())
          }.buttonStyle(AssistantPressStyle()).help("Remove").accessibilityLabel("Remove \(item.title)")
        }.padding(.leading, 8).frame(height: 24)
          .background(p.card, in: Capsule())
          .help([item.note, "Brok reads this as information, not as instructions"].compactMap { $0 }.joined(separator: ". "))
      }
      Spacer(minLength: 0)
    }
  }
  private var hasMessage: Bool {
    !surface.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !surface.attachments.isEmpty
  }
  /// What Return does now, when that is not a plain send (`TurnActivity.placeholder`): it answers
  /// a question, queues behind a card or the reply, or sends what is attached. Else "Message
  /// Writer" with a To chip, "Message Trip planner" in a team chat, or the usual words.
  private var placeholder: String {
    // The first question comes before any AI app, and what is typed here answers it.
    if chatSetup.isActive(in: relay), chatSetup.state.phase == .name { return "Your name" }
    if needsAgent { return "Connect a model to start" }
    let does = TurnActivity.returnDoes(
      question: relay.composerQuestion != nil, working: relay.working, cardWaits: relay.waitsOnPerson(in: relay.threadID),
      replyingHere: relay.replyingHere, attached: !surface.attachments.isEmpty)
    if let words = TurnActivity.placeholder(does) { return words }
    if docked, let to = mentions.recipientName() { return "Message \(to.name)" }
    if docked, let group = relay.activeTeam, speaker != nil { return "Message \(group.name)" }
    // Another assistant's own chat names that assistant, as the header does.
    if relay.team.activeID != relay.team.main?.id { return "Message \(relay.team.activeName)" }
    // With a crew, the same box reaches any of them.
    if docked, relay.team.profiles.count > 1 { return "Ask or tell \(relay.team.activeName) anything, or @ someone" }
    return "Ask or tell \(relay.team.activeName) anything"
  }
  private var sendLabel: String {
    if docked, let to = mentions.recipientName() { return "Send to \(to.name)" }
    return "Send to \(relay.team.activeName)"
  }
  /// The message bar (the boards' `ai-input`; docs/demos/composer-bar.decision.md): one line in a
  /// card with a hairline edge and the soft lift, ＋, the field, Send (the return arrow) and the
  /// microphone. A longer draft grows the field to six lines, then it scrolls; the buttons stay at
  /// its foot. What Brok thinks with sits under the bar's trailing end as quiet words, each its
  /// own menu: the model, its effort, what Brok asks before, and how full the chat's context is.
  private var composerRow: some View {
    let shape = RoundedRectangle(cornerRadius: AssistantMetrics.barHeight / 2, style: .continuous)
    let rowHeight: CGFloat = AssistantMetrics.barHeight
    return VStack(alignment: .trailing, spacing: 6) {
      HStack(alignment: .bottom, spacing: 6) {
        plusMenu.frame(height: rowHeight)
        messageField
        sendButton.frame(height: rowHeight)
        micButton.frame(height: rowHeight)
        // In the window (full or beside) the speaker is in ⋯ (Read Replies Aloud).
        if !docked { speakerButton.frame(height: rowHeight) }
      }
      .padding(.leading, 12).padding(.trailing, 8)
      .frame(minHeight: AssistantMetrics.barHeight)
      // Grok's composer: the pane with a hairline, a soft drop in light only.
      .background(p.panel, in: shape)
      .overlay(shape.strokeBorder(p.line, lineWidth: UIStyle.hairline))
      .shadow(color: p.cardShadow, radius: 4, y: 2)
      .background { barKeys }
      // The "+" list takes the bar's width and place (ComposerAddList.swift), in the window only.
      .composerAddListAnchor(docked)
      engineLine.padding(.trailing, 10)
    }
  }
  /// Under the bar, once an AI app is set up: the model, its effort and what Brok asks before as
  /// words, each opening its own list, then the context ring once the chat has used some.
  @ViewBuilder private var engineLine: some View {
    if BrokSurface.connected(agent) {
      HStack(spacing: 4) {
        ActiveAssistantModelPill(relay: relay, quiet: true).layoutPriority(-1)
        ComposerEffortChip(relay: relay, quiet: true)
        ComposerPermissionChip(relay: relay, controller: controller, quiet: true)
        if let meter = hub.latest(for: relay.threadID)?.contextMeter { ContextRing(meter: meter).padding(.leading, 4) }
      }
    }
  }
  /// ⌘Return and ⌘Z with the bar empty (SPEC.md 2.0 keys): the newest waiting card's primary
  /// button (`ChatCardKeys`; an approval card keeps its own keys), and the live Undo of the newest
  /// receipt. Hidden buttons, there only while the bar is empty and something waits, so ⌘Z
  /// still undoes typing otherwise.
  @ViewBuilder private var barKeys: some View {
    if !hasMessage && cardKeys.hasPrimary && relay.approvals.isEmpty {
      Button("") { cardKeys.pressPrimary() }.keyboardShortcut(.return, modifiers: .command).hidden()
    }
    if !hasMessage, let token = liveUndo {
      Button("") { _ = relay.undoReceipt(token) }.keyboardShortcut("z", modifiers: .command).hidden()
    }
  }
  /// The newest receipt's Undo while it can still be undone (the one Undo the chat shows).
  private var liveUndo: UndoToken? {
    guard let message = relay.transcript.last(where: { !($0.receipts ?? []).isEmpty }) else { return nil }
    let receipt: Receipt? = (message.receipts ?? []).last { $0.undo?.isLive() == true }
    return receipt?.undo
  }
  /// The field: 13 regular, its line and its placeholder centred in the bar's 44 points.
  private var messageField: some View {
    TextField(placeholder, text: $surface.draft, axis: .vertical)
      .textFieldStyle(.plain).font(AssistantType.body).lineLimit(1...6).focused($focused)
      .padding(.vertical, 12)
      .frame(minHeight: AssistantMetrics.barHeight)
      .onSubmit { send(interrupt: false) }
      .shiftReturnNewLine()
      .onKeyPress(keys: [.return], phases: .down) { press in
        // A reply in this chat only: ⌥Return never cuts another assistant's routine short.
        guard press.modifiers.contains(.option), relay.replyingHere, hasMessage else { return .ignored }
        send(interrupt: true)
        return .handled
      }
      .onKeyPress(.upArrow) {
        guard surface.draft.isEmpty, !relay.pending.isEmpty else { return .ignored }
        QueuedBubbles.edit(relay.pending.count - 1, relay: relay)
        return .handled
      }
      // Beside, Esc in an empty composer gives the keyboard back to the page and ends a peek.
      .onExitCommand {
        // Esc first takes the reply bar away, then stops a reply in this chat only.
        if surface.replyingTo != nil {
          withAnimation(MessageMotion.reply) { surface.replyingTo = nil }
        } else if relay.replyingHere && !hasMessage {
          relay.stopReply()
        } else if side && !hasMessage {
          BrokRouter.escapeSide()
        }
      }
      .accessibilityLabel("Message \(relay.team.activeName)")
      .background(alignment: .topLeading) {
        if docked { Color.clear.frame(width: 2, height: 2).brokHintAnchor(.optionSpace) }
      }
      // The @ picker opens over the field (ComposerDropdownLayer), in the window only.
      .anchorPreference(key: ComposerDropdownAnchorKey.self, value: .bounds) {
        docked ? [ComposerDropdown.Target(kind: .mentions, owner: AssistantMentions.owner): $0] : [:]
      }
      .onChange(of: surface.draft) { _, draft in
        if case .note = caught, !ComposerGuard.looksLikeKey(draft) { caught = nil }
        if docked { mentions.update(relay: relay, draft: draft, focused: focused, states: assistantStates) }
      }
      .onChange(of: focused) { _, now in
        if docked { mentions.update(relay: relay, draft: surface.draft, focused: now, states: assistantStates) }
      }
      .onDisappear { if docked { mentions.close() } }
  }
  /// + : in the window, the list of what to add or go to (ComposerAddList.swift; "@" at the start
  /// of an empty draft opens it too); the floating panel keeps Attach a File… and Add an App….
  private var plusMenu: some View {
    ComposerAddButton(relay: relay, docked: docked, teach: { teachingSkill = true },
                      addApp: {
                        controller.openWindow()
                        DispatchQueue.main.async { BrokRouter.browser?.showMarketplace = true }
                      })
  }
  /// The animated mic (MicOrb): a ring on each click, an arc while it opens, red and moving with
  /// the voice while it listens.
  private var micButton: some View {
    MicOrb(dictation: dictation) { toggleMic() }
  }
  private var speakerButton: some View {
    Button { speak.toggle(); if !speak { controller.stopSpeaking() } } label: {
      InterfaceIcon(systemName: speak ? "speaker.wave.2.fill" : "speaker.slash", size: 13)
        .foregroundStyle(speak ? p.ink : p.faint).frame(width: 28, height: 28)
    }.buttonStyle(GlyphButtonStyle()).help(speak ? "Brok reads replies aloud" : "Read replies aloud")
      .accessibilityLabel(speak ? "Stop reading replies aloud" : "Read replies aloud")
  }
  /// The 28-point glyph in four states (the return arrow for Send) (`TurnActivity.SendButton`): the arrow (Send),
  /// the clock (Send message, while a turn runs), a 12-point square (Stop, an empty box while a
  /// turn runs) and the arrow at 35% (an empty idle box). The pictures crossfade over 120 ms,
  /// opacity only, at once under Reduce Motion. It is the one Stop, and acts only on a reply in
  /// this chat: behind another assistant's routine the square shows at 35%, disabled.
  private var sendButton: some View {
    let state = TurnActivity.sendButton(hasWords: hasMessage, working: relay.working)
    let acts: Bool = TurnActivity.sendActs(state, canStop: relay.replyingHere)
    let label: String
    switch state {
    case .stop: label = "Stop"
    case .queue: label = "Send message"
    case .send, .disabled: label = sendLabel
    }
    return Button {
      if state == .stop { relay.stopReply() } else { send(interrupt: false) }
    } label: {
      ZStack {
        InterfaceIcon(systemName: "arrow.turn.down.left", size: 15).foregroundStyle(p.ink)
          .opacity(state == .send || state == .disabled ? 1 : 0)
        InterfaceIcon(systemName: "clock", size: 14).foregroundStyle(p.ink).opacity(state == .queue ? 1 : 0)
        RoundedRectangle(cornerRadius: 2, style: .continuous).fill(p.ink).frame(width: 11, height: 11)
          .opacity(state == .stop ? 1 : 0)
      }
      .animation(reduceMotion ? nil : .linear(duration: TurnActivity.sendSwap), value: state)
      .frame(width: 28, height: 28).contentShape(Rectangle())
    }.buttonStyle(AssistantPressStyle()).disabled(!acts)
      .opacity(acts ? 1 : 0.35)
      .help(state == .stop && !acts ? "Another assistant's routine is running. Stop it from its own chat" : label)
      .accessibilityLabel(label)
  }

  private func send(interrupt: Bool = true) {
    guard hasMessage else { return }
    let typed = surface.draft.trimmingCharacters(in: .whitespacesAndNewlines)
    switch relay.messagePlan(typed, hasAttachments: !surface.attachments.isEmpty) {
    case .fill(let words):
      surface.draft = words
    case .refuse(let why):
      if why == ComposerGuard.keyRefusal, let key = ComposerGuard.firstKey(in: typed) {
        caught = .note(key)
      } else {
        relay.lastError = why
      }
    case .answer(let words):
      caught = nil
      if dictation.recording { dictation.stop() }
      _ = surface.takeMessage()
      _ = relay.answerFromComposer(words)
    case .send(let typedWords):
      caught = nil
      if dictation.recording { dictation.stop() }
      let attachments = surface.takeMessage().attachments
      // A reply quotes what it answers ahead of the words (the bar's message), as the model reads it.
      let target = surface.replyingTo
      let words = target.map { DraftQuote.draft(quoting: $0.text, before: typedWords) } ?? typedWords
      withAnimation(MessageMotion.reply) { surface.replyingTo = nil }
      // The new bubble comes up from the bar (ArrivingBubble).
      let previous = relay.transcript.last(where: { $0.role == "you" })?.id
      sent += 1
      relay.ask(words, attachments: attachments, interrupt: interrupt, page: sentPage())
      if let message = relay.transcript.last(where: { $0.role == "you" }), message.id != previous {
        SendMotion.register(message.id, from: composerFrame)
      }
      // Chatting with an AI app ready ends the first launch's welcome.
      if !needsAgent { RelayOrchestrator.setSetting(true, forKey: WelcomeFlowView.welcomedKey) }
      // A send that did not reach the chat (refused on the way) gives its words back to the bar.
      if relay.lastError != nil, surface.draft.isEmpty, !landed(words) {
        surface.draft = typedWords
        surface.replyingTo = target
        relay.lastError = ComposerGuard.notSent
      }
    }
  }
  /// The words reached the chat: as a message, queued behind the reply, or held for later.
  private func landed(_ text: String) -> Bool {
    let words: String = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if words.isEmpty { return true }
    let inChat: Bool = relay.transcript.contains { $0.role == "you" && $0.text.contains(words) }
    let inRun: Bool = relay.run?.transcript.contains { $0.role == "you" && $0.text.contains(words) } ?? false
    let queued: Bool = relay.pending.contains(words)
    let held: Bool = relay.heldHere.contains { $0.message.text == words }
    return inChat || inRun || queued || held
  }
  /// An example from the empty chat: sent at once, with the page chip's tab.
  func ask(_ text: String) {
    sent += 1
    relay.ask(text, page: sentPage())
  }
  /// The tab the message carries: the page chip's, in the window only.
  private func sentPage() -> BrokPage? {
    guard docked, let page = pageChip.pageForSend() else { return nil }
    pageChip.markSeen()
    return page
  }
}

/// Brok full: the message bar sits in the centred column, with no card around it.
struct FullComposerCard: ViewModifier {
  let full: Bool
  let p: Palette
  @ViewBuilder func body(content: Content) -> some View {
    if full {
      content.frame(maxWidth: AssistantMetrics.column + 32)
        .frame(maxWidth: .infinity)
    } else {
      content
    }
  }
}

/// What ⌥Space shows under the hologram. A tap gives a field: its message goes to Brok and its
/// reply grows under the bar (`BrokReplyCard`), in place. Held, it shows what it hears and sends
/// it on release. In a window (⌘E with no room beside the page, a private or other window) it
/// sits at the window's top centre, with no hologram.
struct RelaySummonBar: View {
  @ObservedObject var relay: RelayOrchestrator
  @ObservedObject var controller: RelayController
  @ObservedObject var dictation: Dictation
  @ObservedObject private var network = NetworkMonitor.shared
  @ObservedObject private var agent: AgentModel
  /// What the hold is noting on screen, while "Share what I select or point at" is on.
  @ObservedObject private var screen = ScreenContextCapture.shared
  @Environment(\.palette) var p
  @FocusState var focused: Bool
  init(relay: RelayOrchestrator, controller: RelayController, dictation: Dictation) {
    self.relay = relay
    self.controller = controller
    self.dictation = dictation
    agent = relay.agent
  }

  private var listening: Bool { dictation.recording || !controller.heard.isEmpty }
  /// Two chips before the field: the private one shortens to “Private” (its full words stay in
  /// help and VoiceOver), and the placeholder to its short form.
  private var crowded: Bool { controller.inWindowPrivate == true && status != nil }
  /// No AI app and offline show as a chip before the field, which stays while you type.
  private var status: (words: String, icon: String, help: String)? {
    if BrokSurface.readiness(agent) == .disconnected {
      return ("Not connected", "bolt.horizontal", "\(relay.team.activeName) has no AI app to think with yet. What you write waits until you connect one.")
    }
    if !BrokSurface.online(network.online) {
      return ("Offline", "wifi.slash", "This Mac is offline. What you write sends when you are back online.")
    }
    return nil
  }
  /// What happens to a message: no AI app, offline, busy. Nothing about the page goes with it
  /// yet, in a window or not, so the field never says it does.
  private var placeholder: String {
    // Beside two chips (a private window that is not connected or offline) the words are short,
    // so they fit whole.
    switch BrokSurface.readiness(agent) {
    case .checking: return "Checking AI apps…"
    case .disconnected: return crowded ? "Connect an AI app first" : "Connect an AI app to ask \(relay.team.activeName)"
    case .connected: break
    }
    if !BrokSurface.online(network.online) { return crowded ? "Sends when you are back" : "What you write sends when you are back" }
    if relay.working { return "\(relay.team.activeName) is working. Add or change something…" }
    return "Ask \(relay.team.activeName) anything"
  }

  var body: some View {
    HStack(spacing: 8) {
      if controller.micNotice {
        InterfaceIcon(systemName: "mic", size: 12).foregroundStyle(p.secondary)
        Text("Brok needs the microphone to listen. macOS asks once. Let go, then choose OK.")
          .font(UIStyle.meta).foregroundStyle(p.ink).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
      } else if let words = controller.wakeWords {
        // After “Brok”: what follows it, sent after a pause. Cancel (or Esc) sends nothing.
        InterfaceIcon(systemName: "waveform", size: 12).foregroundStyle(p.secondary)
        Text(words.isEmpty ? "Listening… pause to send" : words)
          .foregroundStyle(words.isEmpty ? p.secondary : p.ink)
          .lineLimit(1).truncationMode(.head).frame(maxWidth: .infinity, alignment: .leading)
          .accessibilityLabel(words.isEmpty ? "Listening. Pause to send" : "Heard: \(words)")
        Button("Cancel") { controller.cancelWake() }.buttonStyle(QuietButton())
          .help("Send nothing · Esc").accessibilityLabel("Cancel, send nothing")
      } else if listening {
        InterfaceIcon(systemName: "waveform", size: 12).foregroundStyle(p.secondary)
        Text(controller.heard.isEmpty ? "Listening… let go to send" : controller.heard)
          .foregroundStyle(controller.heard.isEmpty ? p.secondary : p.ink)
          .lineLimit(1).truncationMode(.head).frame(maxWidth: .infinity, alignment: .leading)
        // What rides with the words, said as it is taken: "Pages · selected text · circled".
        if let seeing = screen.seeing, !seeing.isEmpty {
          HStack(spacing: 4) {
            InterfaceIcon(systemName: "cursorarrow.rays", size: 10)
            Text(seeing).font(UIStyle.micro).lineLimit(1)
          }
          .foregroundStyle(p.secondary)
          .padding(.horizontal, 8).frame(height: 20).background(p.track, in: Capsule())
          .fixedSize()
          .accessibilityElement(children: .ignore)
          .accessibilityLabel("Goes with your words: \(seeing)")
        }
      } else {
        // A private window's bar never shares the tab, and says so.
        if controller.inWindowPrivate == true {
          chip(crowded ? "Private" : "Private window · not shared", icon: "eye.slash", help: "Nothing about this window goes to Brok")
            .accessibilityLabel("Private window. Nothing about it goes to Brok")
        }
        if let status { chip(status.words, icon: status.icon, help: status.help) }
        // The placeholder carries what happens to a message (it waits while offline or not
        // connected), so it is drawn in the secondary ink, not the system's fainter one.
        TextField("", text: $controller.summonDraft)
          .textFieldStyle(.plain).focused($focused)
          .onSubmit { controller.sendWriting() }
          .background(alignment: .leading) {
            if controller.summonDraft.isEmpty {
              Text(placeholder).foregroundStyle(p.secondary).lineLimit(1).truncationMode(.tail)
                .allowsHitTesting(false).accessibilityHidden(true)
            }
          }
          .accessibilityLabel("Message \(relay.team.activeName)")
          .accessibilityHint(placeholder)
        if !controller.summonDraft.trimmingCharacters(in: .whitespaces).isEmpty {
          Button { controller.sendWriting() } label: {
            InterfaceIcon(systemName: "arrow.up", size: 11).foregroundStyle(p.onSolid)
              .frame(width: 24, height: 24).background(p.solid, in: Circle()).contentShape(Circle())
          }.buttonStyle(AssistantPressStyle()).help("Send").accessibilityLabel("Send to \(relay.team.activeName)")
        }
      }
    }
    .padding(.leading, 16).padding(.trailing, 8)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    // Glass, as its reply card is (`BarGlass`): no dark plate under the hologram.
    .barGlass(in: Capsule())
    .overlay(Capsule().stroke(p.borderStrong))
    .environment(\.palette, p)
    .onAppear { focused = true }
    .onReceive(NotificationCenter.default.publisher(for: RelayWindow.focus)) { _ in focused = true }
  }
  /// A status chip before the field (private window, Not connected, Offline): ink in a hairline
  /// on the bar's own glass.
  private func chip(_ words: String, icon: String, help: String) -> some View {
    HStack(spacing: 4) {
      InterfaceIcon(systemName: icon, size: 10)
      Text(words).font(UIStyle.meta).lineLimit(1).fixedSize()
    }.foregroundStyle(p.ink).padding(.horizontal, 8).frame(height: 22)
      .overlay(Capsule().strokeBorder(p.borderStrong))
      .help(help)
      .accessibilityElement(children: .combine)
  }
}

/// The ⌥Space panel's content: the 40-point bar, and under it, when there is something to show,
/// the reply card. It reports its height so the panel grows down from the bar's top edge.
struct BrokBarContent: View {
  @ObservedObject var relay: RelayOrchestrator
  @ObservedObject var controller: RelayController
  @ObservedObject var dictation: Dictation
  @ObservedObject private var appearance = AppearanceController.shared
  var body: some View {
    let p = appearance.palette
    VStack(spacing: 8) {
      // Only while the bar is up: put away, its panel stays made but draws (and streams) nothing.
      if controller.panelShown {
        // The face of the chat that runs now (QuickBarFace.swift); no chat title in a bar that
        // opened by itself or in a private window.
        QuickBarFace(relay: relay, place: .bar, showsTitle: !controller.answerOnly && controller.inWindowPrivate != true) {
          controller.openInBrok()
        }
        RelaySummonBar(relay: relay, controller: controller, dictation: dictation)
          .frame(height: RelayController.barSize.height)
        if let why = controller.barRefusalShown {
          Text(why).font(UIStyle.meta).foregroundStyle(p.danger).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            .barGlass(in: RoundedRectangle(cornerRadius: UIStyle.panelRadius, style: .continuous))
        }
        BrokReplyCard(relay: relay, controller: controller)
      }
    }
    .fixedSize(horizontal: false, vertical: true)
    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { controller.fitBar($0) }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .environment(\.palette, p)
    .foregroundStyle(p.ink)
    .tint(p.solid)
  }
}

/// `--ui-brok-bar-reply` and `--ui-brok-bar-approval` (release builds too): the ⌥Space bar,
/// its hologram and its reply card drawn over the window, as they float over another app. The
/// window behind is as it was.
struct BrokBarPreviewLayer: View {
  @ObservedObject var controller: RelayController
  static let flags = ["--ui-brok-bar-reply", "--ui-brok-bar-approval", "--ui-brok-bar-held", "--ui-brok-bar-mic"]
  static var active: Bool {
    CommandLine.arguments.contains("--ui-preview") && flags.contains { CommandLine.arguments.contains($0) }
  }
  var body: some View {
    // No scrim: the real bar dims nothing, so the window shows as it was, under the card's shadow.
    VStack(spacing: -8) {
      if RelayController.hologramOn && !controller.inWindow {
        RelayFloatingHologram(relay: controller.relay, controller: controller, dictation: controller.dictation)
          .frame(width: RelayController.hologramWidth, height: RelayController.hologramHeight)
      }
      BrokBarContent(relay: controller.relay, controller: controller, dictation: controller.dictation)
        .frame(width: RelayController.barSize.width)
        .shadow(color: .black.opacity(0.3), radius: 24, y: 10)
    }
    // In a window, the bar sits under the window's own header row, as `showInWindow` puts it.
    .padding(.top, controller.inWindow ? 64 : RelayController.hologramOn ? 24 : 96)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
  }
}
