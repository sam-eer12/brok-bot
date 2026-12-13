import AppKit
import Combine
import CoreGraphics
import BrokKit

/// One Relay turn: starting it, the connect cards it needs, a new chat, sending what waited, and
/// its end (`ended`).
extension RelayOrchestrator {
  /// The latest brief's “Waiting on you” items, with the chat and prompt that started it, so the
  /// chat shows them as a read-only card under that brief (this launch only; the reply repeats it).
  struct BriefWaiting: Equatable {
    let threadID: String
    let prompt: String
    let items: [RelayBriefing.Waiting]
  }

  /// The brief card for the chat on screen.
  var briefCard: BriefWaiting? { briefWaiting?.threadID == threadID ? briefWaiting : nil }

  /// `request`: the person's own message turn, kept as it was sent, with its
  /// own copy of its documents, so the AI app's usage limit can hold it (`holdLimited`). Turns
  /// Brok starts itself have none and are never held.
  func turn(_ prompt: String, attached: [BrokAttachment] = [], page: BrokPage? = nil,
                    userMessages: Int = 0, windowMessages: Int = 0, brief: String? = nil, byPerson: Bool = false,
                    request: Held? = nil, shown: [String]? = nil) {
    if let earlier = turnRequest { Self.dropFiles(earlier.held) }
    turnRequest = nil
    // The person's message is one request in the step journal, whichever send of it this is: a
    // hold or a connect card sends it again under its own id, Try again under the id the journal
    // kept for these words (`StepJournal`).
    var request = request
    let words: String = StepJournal.words(request?.message.text ?? prompt)
    if tryingAgain, request != nil, let same = browser.stepJournal.current(threadID, words: words) {
      request?.message.id = same
    }
    let journal: String? = request?.id
    if let request, let copies = Self.keptCopy(request.attachments) {
      var kept = request
      kept.attachments = copies
      turnRequest = (thread: threadID, held: kept)
    }
    let requestID = turnRequest?.held.id
    turnNeeds[threadID] = nil
    turnBrief = brief
    turnSerial += 1
    turnTry = nil
    personTurn = byPerson
    personWords = byPerson ? (request?.message.text ?? prompt) : nil
    if byPerson, let personWords {
      lastRequest[threadID] = personWords
      PersonSaid.shared.said(personWords, site: page.flatMap { URL(string: $0.url)?.host }, thread: threadID)
    }
    // Receipts, lines and the plan card are this turn's from here on (RelayAssistantTools.swift).
    desk.facts[threadID] = nil
    desk.plans[threadID] = nil
    // What the turn brings in from outside, for a new memory's defaults (`MemoryTurn`): a page or
    // a file on the message, or a turn nobody typed (a report, a hand-off's result, a check-in).
    // The host binding (the page chip): `current_page` reads only this tab, and `agent_start` here
    // binds only to it. It lasts for this turn only; a private tab never binds.
    frames.begin(
      frameNow(
        thread: threadID, readOutside: !byPerson || page != nil || !attached.isEmpty,
        page: page?.isPrivate == false ? page : nil))
    let serial = turnSerial
    sending = true
    cancelTurn = false
    // The active assistant thinks with its own engine when it has one (its route).
    restoreAfterLimit(team.activeID)
    let engine = assistantEngine(team.active)
    var target = AgentModel.DispatchTarget(
      mode: .anywhere, provider: engine.provider, model: engine.model, effort: engine.effort, actions: true, mac: true,
      relay: true, initiator: .relay)
    target.attached = attached
    let chat = threadID
    let profileID = team.activeID
    // The words the person wrote, as the turn will save them: in the chat from now (`outgoing`).
    var people: [AgentMessage] = (shown ?? (byPerson ? [prompt] : nil)).map { AgentMessage.written($0, attached: attached) } ?? []
    // A message sent again after a usage limit is already in the chat, with no reply under it:
    // the new AI app answers that bubble rather than a second copy of the same words.
    if request?.retried == true, let words = people.last?.text, Self.awaitsReply(words, in: transcript) {
      people = []
      target.written = []
    }
    let pressed = Date()
    outgoing = people.isEmpty ? nil : Outgoing(threadID: chat, messages: people, at: pressed)
    if let first = people.first {
      target.written = people
      sendPressed = (message: first.id, at: pressed)
    }
    Task {
      defer {
        sending = false
        outgoing = nil
      }
      // What this assistant remembers for these words rides in the turn's context.
      await prepareMemory(request: prompt, thread: chat, profileID: profileID)
      do {
        if let journal { browser.stepJournal.nextTurn(in: chat, is: journal, words: words) }
        defer { browser.stepJournal.settle(chat) }
        let id = try await agent.dispatch(prompt, into: chat, create: true, as: target)
        if cancelTurn, let run = agent.hub.run(for: id) {
          // What the user sent after the Stop still goes, once this turn has ended.
          redirecting = !pending.isEmpty
          agent.hub.stop(run)
        } else if !cancelTurn {
          // Held, failed and automatic turns do not count. Queued messages retain their own
          // origins even when several are delivered together in this turn.
          if userMessages > 0 { GuideCenter.shared.record(.messageReached) }
          for index in 0..<userMessages {
            HintCenter.shared.recordMessage(inWindow: index < windowMessages)
          }
        }
        cancelTurn = false
      } catch {
        frames.end(chat, serial: serial)
        turnBrief = nil
        // A check-in that couldn't start is over: left set, the person's next message would count
        // as unattended and its approvals would be refused.
        proactiveTurn = false
        checkInTurn = false
        // Nothing started: what waited goes with the user's next message instead. This turn's
        // own documents were never staged, so their waiting files go now.
        ComposerContext.discard(attached.flatMap(\.filePaths), keeping: [])
        var carded = false
        if let kept = turnRequest, kept.held.id == requestID {
          turnRequest = nil
          // The assistant's AI app is missing or signed out: the person's message waits on a card
          // to connect it, in place of the plain line (ConnectNeed.aiApp).
          let words = error.localizedDescription
          if words == ConnectNeed.noAIApp || words == ConnectNeed.signedOut(engine.provider), kept.held.userMessage {
            showConnectCards(ConnectCards(threadID: kept.thread, request: kept.held, needs: [.aiApp(engine.provider)]))
            carded = true
          } else {
            Self.dropFiles(kept.held)
          }
        }
        // Words that could not start stay in the chat, marked Not sent, for Send again: nothing
        // holds them now.
        if !carded, let first = people.first {
          // A new chat's first message has no saved chat yet: this makes it, named as its turn would have.
          let title = String((first.text.isEmpty ? (first.attached?.first ?? "") : first.text).prefix(100))
          unsent = Set(people.filter { agent.postHostMessage($0, into: chat, title: title, provider: engine.provider) }.map(\.id))
        }
        // SPEC 2.4's failure line, with the reason in plain words or none (never system text).
        if !carded { lastError = TurnFailure.couldNotAnswer(team.activeName, reason: error.localizedDescription, app: engine.provider.name) }
      }
    }
  }

  /// The connections the person's last message needed and did not have, one card each under the
  /// reply (ConnectNeedCard), holding the message as it was sent. They stay until the next
  /// message, New chat or Continue; this launch only.
  struct ConnectCards: Equatable {
    let threadID: String
    let request: Held
    let needs: [ConnectNeed]
  }

  /// The connect cards of the chat on screen.
  var connectCardsHere: ConnectCards? { connectCards?.threadID == threadID ? connectCards : nil }

  /// A tool refused because a connection is missing (BrowserModel.handle): one card per missing
  /// connection per turn, shown when the turn ends.
  func noteNeed(_ need: ConnectNeed, thread: String) {
    guard turnNeeds[thread]?.contains(need) != true else { return }
    turnNeeds[thread, default: []].append(need)
  }
  func showConnectCards(_ cards: ConnectCards) {
    clearConnectCards()
    connectCards = cards
  }
  /// The cards go, and the documents their message kept with them.
  func clearConnectCards() {
    if let cards = connectCards { Self.dropFiles(cards.request) }
    connectCards = nil
  }
  /// Continue, on a connect card: the same message goes again once, as a new message of the
  /// person's, with what it carried. It is a new turn; on a warm thread it keeps that thread's
  /// capability, which holds no earlier answer, so every step asks again and no send or write
  /// of the earlier turn is carried or resumed. A reply still running is not cut: the message
  /// waits for it.
  func continueAfterConnect(byPerson: Bool = true) {
    guard let cards = connectCards, cards.threadID == threadID else { return }
    // A step of this message has an unknown outcome: it never goes again by itself, and the card
    // waits for Continue (the step asks then, `StepJournal`).
    if !byPerson, case .waits = browser.stepJournal.resend(request: cards.request.id) { return }
    // Its documents go with the message now, so they are not dropped with the cards.
    connectCards = nil
    let item = cards.request
    ask(item.message.text, attachments: item.attachments, interrupt: false, page: item.page, inWindow: item.inWindow,
        userMessage: true, request: item.id)
  }
  /// A copy of each attached document in the waiting folder: the turn's start deletes the waiting
  /// files it staged, and a held turn goes again with the same documents. nil, with nothing left
  /// behind, when a copy cannot be made (the turn is then never held).
  private static func keptCopy(_ attachments: [BrokAttachment]) -> [BrokAttachment]? {
    var kept: [BrokAttachment] = []
    for var attachment in attachments {
      if var document = attachment.document {
        let source = URL(fileURLWithPath: document.path)
        do {
          let copy = try ComposerContext.attachmentURL(
            name: "document", extension: source.pathExtension.isEmpty ? "bin" : source.pathExtension)
          try FileManager.default.copyItem(at: source, to: copy)
          try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: copy.path)
          document.path = copy.path
          attachment.document = document
        } catch {
          ComposerContext.discard(kept.flatMap(\.filePaths), keeping: [])
          return nil
        }
      }
      if var picture = attachment.picture {
        let source = URL(fileURLWithPath: picture.path)
        do {
          let copy = try ComposerContext.attachmentURL(
            name: "picture", extension: source.pathExtension.isEmpty ? "jpg" : source.pathExtension)
          try FileManager.default.copyItem(at: source, to: copy)
          try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: copy.path)
          picture.path = copy.path
          attachment.picture = picture
        } catch {
          // The copy of this chip's document, made just above, goes too.
          ComposerContext.discard(kept.flatMap(\.filePaths) + [attachment.document?.path].compactMap { $0 }, keeping: [])
          return nil
        }
      }
      kept.append(attachment)
    }
    return kept
  }
  /// Deletes a held or kept message's own document files.
  static func dropFiles(_ item: Held) {
    ComposerContext.discard(item.attachments.flatMap(\.filePaths), keeping: [])
  }
  /// Brok keeps one conversation: nothing in the app starts another. This replaces it only when
  /// the person deleted it (`force`, even mid-turn: a running chat cannot be deleted) and for the
  /// checks; the old one stays in Brok's threads (and in `pastThreadIDs`, so it is still known
  /// as Brok's).
  func newChat(force: Bool = false) {
    guard force || !working else { return }
    cancelWelcome()
    BrokChatSetup.shared.cancelPending(self)
    // The current chat was deleted: its usage-limit holds go with it, and what was learned in it.
    if force {
      let gone = state.threadID
      for item in held where item.message.threadID == gone { discardHeld(item.id) }
      forgetChatMemory(gone)
    }
    // A deleted chat, or one with nothing in it, is not worth going back to.
    state.pastThreadIDs = BrokChat.past(
      state.pastThreadIDs ?? [], leaving: state.threadID, keep: !force && hasMessages(state.threadID))
    frames.unbindPage(state.threadID)
    state.threadID = UUID().uuidString
    // The pages Relay read from the page chip belonged to the chat left (or deleted).
    CollectedPages.forget(owners: [CollectedPages.relayOwner])
    turnBrief = nil
    knownCache = nil
    // Messages left waiting in the chat left never go: their document files go now.
    dropPending()
    clearConnectCards()
    reminderNotice = nil
    stopNotice = nil
    answered = []
    save()
  }
  /// The report turn for a finished delegated run — what the decider can choose to hold.
  fileprivate func reportFinished(_ run: AgentRun, outcome: RunRecord.Outcome) {
    let title = String(run.spec.title.prefix(120))
    turn("A run you delegated finished (\(outcome.rawValue)): run \(run.spec.threadID), “\(title)”. Check it with agent_status and tell me the result in one or two sentences.")
  }
  /// A turn Brok starts on its own in the active assistant's chat (a hand-off's result): never
  /// the person's, so it is the lower trust class.
  func startOwnTurn(_ prompt: String) { turn(prompt) }
  /// The messages that waited for the chat go as one turn, once it is free: after a turn ends, or
  /// after a hand-off that was being dispatched into it failed to start. `interrupted`: they
  /// stopped the turn before.
  func sendPending(interrupted: Bool = false) {
    guard !working, !pending.isEmpty else { return }
    let words = RelaySteering.prompt(pending)
    let shown: [String] = pending.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    let next = (interrupted ? "I interrupted you. Keep the work already done and continue with this:\n" : "") + words
    let attached = pendingContext.flatMap(\.attachments)
    let page = pendingContext.last?.page
    let userMessages = pendingContext.filter(\.userMessage).count
    let windowMessages = pendingContext.filter { $0.userMessage && $0.inWindow }.count
    // Only the person's words make it their turn: a paired-app request riding along does not.
    let byPerson = userMessages > 0 && pendingContext.allSatisfy(\.userMessage)
    // The person's words as kept for sending again (a usage-limit hold, a connect card's
    // Continue): without the lead-in, which only this live turn needs.
    // One message that waited keeps the request it was sent again as; several are a new one.
    let same: String? = pendingContext.count == 1 ? pendingContext[0].request : nil
    let request = Held(message: HeldMessage(id: same ?? UUID().uuidString, text: shown.joined(separator: "\n"), at: Date(),
                                            reason: .usageLimit), attachments: attached,
                       page: page, inWindow: windowMessages > 0, userMessage: byPerson,
                       retried: pendingContext.contains(where: \.retried))
    let trail = ScreenTrailWatch.enabled ? pendingContext.compactMap(\.trail).last : nil
    pending = []
    pendingContext = []
    if byPerson { noteCorrection(shown.joined(separator: " "), thread: threadID) }
    // A turn carrying a paired app's request is not held (`holdLimited`).
    turn(next, attached: attached + [trail].compactMap { $0 }, page: page, userMessages: userMessages, windowMessages: windowMessages,
         byPerson: byPerson, request: byPerson ? request : nil, shown: shown)
  }
  func ended(_ run: AgentRun) {
    // Done, failed or stopped, Brok's turn on that thread is over.
    let turnFrame = run.spec.relay ? frames[run.spec.threadID] : nil
    if run.spec.relay { frames.end(run.spec.threadID) }
    // Whatever ended, a queued scheduled turn may go now (its owner's chat may be free).
    defer {
      drainScheduled()
      // A run that ended may free a side seat (`sideSeatFree` counts delegated runs too).
      startWaitingHandoffs()
    }
    noteSecureCard(run)
    tallyUsage(run)
    // Get to know you ended: the check-ins card comes next, whatever the reply said. While they
    // are on (the default) it says so, with what they do.
    if checkInsAfterTurn == run.spec.threadID {
      checkInsAfterTurn = nil
      if !dismissedSetupOffersHere.contains(.checkIns) { offerSetup(.checkIns) }
    }
    // Host messages that waited for a chat to be idle go in now (RelayAssistantTools.swift).
    flushHostPosts()
    // A light ask's hidden run: its answer goes back to the asker, and nothing else here
    // concerns it (RelayAsks.swift).
    if finishAsk(run) { return }
    let needs = turnNeeds.removeValue(forKey: run.spec.threadID) ?? []
    // Another assistant spoke first in its own chat: its word, if any, reaches the person, and
    // nothing else here concerns it (it is not work that failed or succeeded).
    let spoke = finishSpeakingElsewhere(run)
    if spoke, run.spec.threadID != threadID {
      // Its word, if any, is unread on its row until its chat is opened.
      if Self.landsWords(run), let speaker = assistantOwning(thread: run.spec.threadID) {
        noteReplyLanded(profileID: speaker, thread: run.spec.threadID)
      }
      return
    }
    // Work that succeeded ends its assistant's failure streak (one notice per streak).
    if !spoke, !run.spec.relay, run.record.outcome == .done { workSucceeded(owner: workOwner(run)) }
    // A handed-over task's run: its result goes back to the asking chat. On another assistant's
    // chat nothing else here concerns it.
    if finishHandoff(run), run.spec.threadID != threadID {
      // The hand-off's result is in its assistant's chat: unread on its row.
      if Self.landsWords(run), let target = assistantOwning(thread: run.spec.threadID) {
        noteReplyLanded(profileID: target, thread: run.spec.threadID)
      }
      return
    }
    // The person stopped a turn of the chat's own, not for a new message: what it handed on stops too.
    if run.spec.relay, run.spec.initiator == .relay, run.record.outcome == .stopped,
      !(redirecting && run.spec.threadID == threadID)
    {
      stopHandedOn(run)
    }
    // A scheduled turn that ran in its owner's own chat (`drainScheduled`).
    if let owner = ownerRun, owner.thread == run.spec.threadID, run.spec.relay {
      endOwnerRun(run, needs: needs)
      return
    }
    defer {
      if run.spec.threadID == threadID || isChild(run.spec.threadID) { HintCenter.shared.recordTurnEnded() }
    }
    // The message turn this run answered, as it was sent: the usage limit may hold it.
    var request: Held?
    if let kept = turnRequest, kept.thread == run.spec.threadID, run.spec.relay, run.spec.initiator == .relay {
      turnRequest = nil
      request = kept.held
    }
    var limited = false
    // The message is kept on its connect cards (`connectCards`).
    var carded = false
    defer { if !limited, !carded, let request { Self.dropFiles(request) } }
    // A reply in a chat no longer on screen: its tags leave its words all the same.
    if run.spec.relay, run.spec.threadID != threadID {
      agent.amendThread(run.spec.threadID) { Self.landReplyTags(in: &$0) }
    }
    if run.spec.threadID == threadID {
      turnBrief = nil
      objectWillChange.send()
      // This turn's receipts, system lines and answers land on its reply (RelayAssistantTools.swift).
      if run.spec.relay { landTurnFacts(run) }
      // Its reply tagged others ("@Writer can you…"): each takes a turn (RelayGroupTurn.swift).
      if run.spec.relay { tagFromReply(run) }
      // The person's third such request: the reply offers a routine (RelayRoutineOffers.swift).
      if run.spec.relay { offerRoutineIfDue(run, byPerson: turnFrame?.byPerson == true) }
      // A turn in the active assistant's chat (the person's, a link's or routine's, a late
      // answer's, a hand-off result's): unread when that chat is not on screen.
      if run.spec.relay, Self.landsWords(run) { noteReplyLanded(profileID: team.activeID, thread: run.spec.threadID) }
      turnMemory = nil
      turnRules = nil
      turnCorrection = nil
      // A scheduled turn in another assistant's chat ends in `endOwnerRun`, not here. Its ledger
      // row (a link's too) is finished or failed (`finishWork`).
      let scheduled: ScheduledTurn? = ownerRun == nil ? activeScheduled : nil
      if scheduled != nil { activeScheduled = nil }
      // The person's reply used its whole step budget: the line, with Resume, under it.
      if run.spec.relay, scheduled == nil, let limit = run.stepLimit { stopNotice = .steps(limit) }
      limited = holdLimited(run, request: request, scheduled: scheduled)
      if !limited, scheduled == nil { pressAnswered(run) }
      if let scheduled { finishWork(scheduled, run: run, held: limited) }
      if let scheduled, !limited {
        if let watch = scheduled.watchID { countWatchTurn(watch, tokens: run.record.tokens) }
        handleScheduled(scheduled.reminder, run: run)
      }
      // The AI app said it is signed out: its connect card holds the message, which goes once
      // after the sign-in (`continueSignedIn`). What waited behind it waits for the sign-in too.
      // A message Brok moved off a usage limit that fails on the next app too (signed out, an
      // expired sign-in, any error) moves on again rather than stopping there (`moveOnAfterFailure`).
      if !limited, run.record.outcome == .stuck, let request, moveOnAfterFailure(run, request: request) {
        carded = true
      } else if !limited, run.signedOut, let request, request.userMessage {
        showConnectCards(ConnectCards(threadID: run.spec.threadID, request: request, needs: [.aiApp(run.spec.provider)]))
        carded = true
      }
      if run.signedOut { holdPendingSignedOut(thread: run.spec.threadID) }
      // OpenCode refused its key: one card under the failure line takes a new one, holding the
      // message, which goes once after Save (`OpenCodeKeyCard`).
      if !limited, !carded, let request, request.userMessage, let failure = OpenCodeKey.failure(run) {
        showConnectCards(ConnectCards(threadID: run.spec.threadID, request: request,
                                      needs: [.aiKey(run.spec.provider, model: run.spec.model, failure)]))
        carded = true
      }
      // A connection the person's message needed was missing: a card for each under the reply.
      if !limited, !carded, !needs.isEmpty, run.record.outcome != .stopped, let request, request.userMessage {
        showConnectCards(ConnectCards(threadID: run.spec.threadID, request: request, needs: needs))
        carded = true
      }
      // Relay spoke first and had something to say: a notification when the user is elsewhere.
      if proactiveTurn, run.record.outcome == .done,
        let reply = run.transcript.last(where: { $0.role == "assistant" })?.text.trimmingCharacters(in: .whitespacesAndNewlines),
        !reply.isEmpty, !RelayProactive.isNothing(reply)
      {
        // Its ideas wait in Activity until done or set aside. The notification holds names and
        // counts only (SPEC I14): the reply and its ideas, which can hold words from mail, stay in
        // the chat and Activity.
        let found = RelayProactive.ideas(in: reply)
        if !found.isEmpty {
          ideas = Array((ideas.filter { idea in !found.contains { $0.id == idea.id } } + found).suffix(6))
        }
        let name: String = team.profiles.count > 1 ? team.activeName : RelayTeam.mainName
        noticeProactive(thread: threadID, title: name, body: Self.ideasBody(name, count: found.count))
      }
      proactiveTurn = false
      checkInTurn = false
      let redirected = redirecting
      redirecting = false
      // What waited for a turn the limit stopped is held with it, never sent into that limit.
      if limited, let limit = run.usageLimit { holdPending(limit, app: run.spec.provider.name, thread: run.spec.threadID) }
      if !pending.isEmpty, run.record.outcome != .stopped || redirected {
        sendPending(interrupted: redirected)
      } else {
        personTurn = false
        drainScheduled()
      }
    } else if !run.spec.relay, [.stuck, .waiting].contains(run.record.outcome), !isChild(run.spec.threadID) {
      // Any other run in Brok that failed or waits for the user: Relay may bring it up.
      let outcome: String = run.record.outcome == .stuck ? "failed" : "is waiting for the user"
      let reason: String = run.error.map { ": \(String($0.prefix(300)))" } ?? ""
      let detail: String = "\(run.spec.provider.name) run “\(String(run.spec.title.prefix(100)))” \(outcome)\(reason)"
      attention.append((run.spec.threadID, detail, workOwner(run)))
      if attention.count > 20 { attention.removeFirst(attention.count - 20) }
    }
    if !run.spec.relay, [.done, .stuck, .stopped].contains(run.record.outcome) {
      HintCenter.shared.recordTaskFinished(threadID: run.spec.threadID)
    }
    if !run.spec.relay, run.record.outcome == .done, !isChild(run.spec.threadID) {
      SessionStatusTexts.shared.taskFinished(run)
    }
    if isChild(run.spec.threadID) {
      objectWillChange.send()
      let outcome = run.record.outcome
      note("\(run.spec.provider.name) finished “\(String(run.spec.title.prefix(60)))”: \(outcome.rawValue.replacingOccurrences(of: "_", with: " "))",
           outcome == .done ? .auto : .user)
      // Relay tells the user what came of it, unless it is already working (it may be waiting
      // on this run) or the user stopped it. With the decider available and the panel closed,
      // a routine success can wait in the activity list instead of spending a turn (fail-open).
      if outcome != .stopped, reportsFinishedWork, !working, !state.paused {
        let summary = run.reportedSummary
          ?? run.transcript.last(where: { $0.role == "assistant" && !$0.text.isEmpty })?.text ?? ""
        let visible = panelVisible()
        Task { [weak self] in
          guard let self else { return }
          guard let triage = await RelayDecider.triageFinishedReport(
            summary: summary, outcome: outcome.rawValue, panelVisible: visible),
            triage.hold
          else {
            self.reportFinished(run, outcome: outcome)
            return
          }
          self.note("Held the finished-run report for later", .auto)
        }
      }
    }
  }
}
