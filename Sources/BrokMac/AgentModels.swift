import Foundation
import BrokKit
import BrokHarness
import SwiftUI

// The values a chat is made of: its messages, the harness it runs on, its task mode, and the
// saved thread record (Conversation).
struct AgentMessage: Identifiable, Codable, Equatable {
  var id = UUID().uuidString
  /// Whole seconds, as Library saves dates (ISO 8601), so a message equals its saved copy.
  var sentAt: Date? = Date(timeIntervalSinceReferenceDate: Date.timeIntervalSinceReferenceDate.rounded(.down))
  var siteID: String? = nil
  var role: String
  var text: String
  /// Pictures in this message, by their path in the library ("chat-images/<id>.png"): the
  /// screenshots the agent took with Brok's browser during the turn.
  var images: [String]? = nil
  /// Bounded, redacted tool labels; absent in older saved threads.
  var activities: [TranscriptActivity]? = nil
  /// Written in a turn with the user's own setup (OwnSetup.applies). History pasted into a fresh
  /// session comes only from turns on the same side, so page text never reaches their servers and
  /// their servers' results never reach a web turn.
  var own: Bool? = nil
  /// What rode with a message to Brok as untrusted data (a pointed part of a page), by its
  /// chip's words. The data itself went only into that turn's prompt, never into `text`.
  var attached: [String]? = nil
  /// Set only on the summary that replaced a condensed range (ChatCondense): the originals it
  /// folded, kept for Show and Undo. Absent in every other message and in older saved threads.
  var condensed: CondensedRange? = nil
  /// Written by Brok itself into the thread, not by a model or the person (a detached job in an
  /// assistant's computer ended, AgentModel.postNotice): fenced data, so memory learning and the
  /// router never take it as Brok's words. Absent in every other message.
  var notice: Bool? = nil
  /// The sites and files this reply's turn read, by host or file name, and the day: the source
  /// line under a chart or diagram (ReplyGraphicPanel). Never page text. Absent when the turn
  /// read nothing, and in older saved threads.
  var read: ReplySources? = nil
  /// What a change that landed shows under this reply (ReceiptCopy): one "Done." line, at most
  /// one card and its Undo. Written by the host from facts, never by a model. Absent in every
  /// other message and in older saved threads.
  var receipts: [Receipt]? = nil
  /// A centred system line written by the host ("Asked Planner and Scout", "You made Inbox
  /// Zero"). Plain text, never a model's words. Absent in every other message.
  var line: String? = nil
  /// The swarm board a count line opens ("Created a swarm of 12 bots", SwarmBoards). Absent in
  /// every other message.
  var swarm: SwarmLink? = nil
  /// Another assistant wrote this message in the chat (a light ask's answer, `assistant_ask`):
  /// its profile id. The chat draws it as that assistant's group bubble with its face. Its words
  /// are untrusted data. Absent in every other message.
  var from: String? = nil
  /// The message a channel post answers (RelayChannel): the person's message a hand-off came
  /// from, or the hand-off post a report or a team note is about, by id. Absent in every other message.
  var re: String? = nil
  /// The assistants a channel post tags ("@Theo …"), by profile id. Absent in every other message.
  var mentions: [String]? = nil
  /// A report's lists under its words: plain text from a model, drawn as text. Absent in every
  /// other message.
  var parts: [Part]? = nil
  struct Part: Codable, Equatable {
    enum Kind: String, Codable { case decisions, files, open }
    var kind: Kind
    var items: [String]
  }
  /// Tap-to-send replies under this message (`QuickReplies`, or the host's first question):
  /// plain text; a tap sends the words as the person's own message. Absent in every other message.
  var chips: [String]? = nil
  /// Apps to connect from this message (`ConnectLink`, never a secret): one link is the connect
  /// card, several are connect chips. Absent in every other message.
  var connect: [ConnectLink]? = nil
  /// The plan card of this reply's turn (`PlanCard`, the `plan` tool), ended: the chat draws its
  /// folded line ("Did 5 steps in 2m 10s.") and opens the steps again. Absent in every other message.
  var plan: PlanCard? = nil
  /// A dashboard card in this reply (`dashboard_make`; `DashboardSpec`, BrokKit/LibraryKinds.swift):
  /// every word is plain text from the model and is drawn as text. Absent in every other message.
  var dashboard: DashboardSpec? = nil
  /// A post for X drafted in this reply (`post_draft`; `PostDraft`), drawn as it will look.
  var post: PostDraft? = nil
  /// A view drawn in this reply (`ui_show`; `UITree`, BrokKit/UITree.swift): every string in it
  /// is plain text from the model and is drawn as text. Absent in every other message.
  var view: UITree? = nil
  /// A view drawn in answer to a press takes the pressed view's place: the person's last message
  /// is the words that press sent (`UITreeKept.press`), however long they waited to go. Its
  /// controls start where the assistant put them. False: the turn answers anything else, or the
  /// pressed view is not in this chat, and the view belongs on the turn's own reply.
  static func redraw(_ tree: UITree, kept: inout UITreeKept, in messages: inout [AgentMessage]) -> Bool {
    guard let asked = messages.last(where: { $0.role == "you" })?.text else { return false }
    for view in kept.pressed(sending: asked) {
      guard let index = messages.firstIndex(where: { $0.id == view && $0.view != nil }) else { continue }
      messages[index].view = tree
      kept.clear(view)
      return true
    }
    return false
  }
  /// The words a fresh session reads for this message: its text, and a drafted post's words,
  /// which the reply does not repeat.
  var contextText: String {
    var parts: [String] = text.isEmpty ? [] : [text]
    if let post { parts.append("[Drafted for X]\n" + post.plain) }
    if let view, view.isValid { parts.append("[Drew a view]\n" + view.plain) }
    return parts.joined(separator: "\n\n")
  }
  /// A "Make it a routine?" card in this reply (`RoutineOffer`, BrokKit/RoutineOffers.swift),
  /// written by the host, never by a model. Absent in every other message.
  var routineOffer: RoutineOffer? = nil
  /// Which of the person's messages each bubble of this reply answers, by the bubble's number
  /// (`ChatBubbles`) and the message's id, when a burst was answered one by one. Written by the
  /// host from the reply's tags. Absent in every other message and in older saved threads.
  var replies: [String: String]? = nil
  /// Its number in the burst it was sent in, from 1, as the model read it (`RelaySteering`).
  /// Absent on a message sent alone and in older saved threads.
  var burstIndex: Int? = nil
  /// The session outside Brok this status text is about, by its id (SessionStatusTexts): the chat
  /// draws Take me there while it still waits. Written by the host. Absent in every other message.
  var waitingSession: String? = nil
  /// The session a status update is about (SessionStatusTexts): a newer update from the same
  /// session replaces it while it is still the chat's last message. Absent in every other message.
  var aboutSession: String? = nil
  /// A report's reel (`ReportReel`, ReportReelCard): lines changed, tests, time and what the
  /// session made. Built by the host from facts, never by a model. Absent in every other message.
  var reel: ReportReel? = nil
  /// The rows of a "Sessions finished" card (`SessionFinishes`, SessionFinishesCard): turns in
  /// other apps that ended with no report to tell. Written by the host. Absent in every other message.
  var finished: [SessionFinish]? = nil
  /// A finished turn's report as one row that opens (`FinishReport`, FinishReportRow), with its
  /// reel inside. Written by the host. Absent in every other message and in older saved threads.
  var report: FinishReport? = nil

  /// The numbered messages of the burst nearest before `end`; empty when that message was sent
  /// alone. An unanswered message above the burst is not part of it.
  static func burst(before end: Int, in messages: [AgentMessage]) -> [AgentMessage] {
    var found: [AgentMessage] = []
    var index: Int = end - 1
    while index >= 0, messages[index].role != "you" { index -= 1 }
    while index >= 0, messages[index].role == "you", let number = messages[index].burstIndex {
      found.insert(messages[index], at: 0)
      if number == 1 { break }
      index -= 1
    }
    return found
  }

  /// The person's messages as the chat keeps them: one for each message written, the chips' names
  /// on the last. The turn saves these, and Brok's chat shows the same ones from the press of
  /// Send (`RelayOrchestrator.outgoing`).
  static func written(_ words: [String], attached: [BrokAttachment]) -> [AgentMessage] {
    words.indices.compactMap { index in
      let lastOne: Bool = index == words.count - 1
      // A chip sent alone within a burst has no words of its own to show.
      if !lastOne, words[index] == BrokAttachment.noWords { return nil }
      var person = AgentMessage(role: "you", text: BrokAttachment.savedWords(words[index], attached: lastOne ? attached : []),
                                attached: !lastOne || attached.isEmpty ? nil : attached.map(\.title))
      if words.count > 1 { person.burstIndex = index + 1 }
      return person
    }
  }
}
/// A harness instance id (HarnessRegistry). Claude Code and Codex keep their historic values;
/// other harnesses use their driver's raw value. Unknown stored values decode unchanged.
struct Provider: RawRepresentable, Codable, Hashable, Identifiable {
  var rawValue: String
  /// "Local model", the single endpoint before the provider table, is OpenCode now: its endpoint
  /// became a connection that OpenCode runs (ProviderStore).
  init(rawValue: String) { self.rawValue = rawValue == "Local model" ? HarnessDriver.opencode.instanceID : rawValue }
  init(_ driver: HarnessDriver) { rawValue = driver.instanceID }
  init(from decoder: Decoder) throws { self.init(rawValue: try decoder.singleValueContainer().decode(String.self)) }
  func encode(to encoder: Encoder) throws {
    var c = encoder.singleValueContainer()
    try c.encode(rawValue)
  }
  static let codex = Provider(.codex)
  static let claude = Provider(.claude)
  static let opencode = Provider(.opencode)
  /// Brok Native, the in-process BYOK engine: the default for new chats and assistants.
  static let brok = Provider(.brok)
  /// Every harness Brok knows, in driver order.
  static var allCases: [Provider] { HarnessDriver.allCases.map(Provider.init) }
  /// Every app whose chats the Agents and Projects lists show: also Antigravity, which Brok reads
  /// but never runs.
  static var listed: [Provider] { HarnessDriver.watched.map(Provider.init) }
  var id: String { rawValue }
  var driver: HarnessDriver? { HarnessDriver(instanceID: rawValue) }
  var binary: String { driver?.binaries.first ?? rawValue }
  /// The name shown in the UI (a custom display name when set).
  @MainActor var name: String { HarnessRegistry.shared.name(self) }
  /// "Claude" for Claude Code (compact labels), otherwise the display name.
  @MainActor var shortName: String { self == .claude ? "Claude" : name }
  /// Claude Code and Codex use Brok's native CLI protocols.
  var isNative: Bool { self == .codex || self == .claude }
  /// An installed harness, which Brok's assistant can think and delegate with. A local model
  /// endpoint is not: it is offered no Relay tools, so it answers only the composer's tasks.
  var thinksForBrok: Bool { driver != nil }
}
enum TaskMode: String, Codable, CaseIterable, Identifiable {
  case auto = "Auto"
  case answer = "Answer"
  case library = "Library"
  case anywhere = "Anywhere"
  case research = "Research"
  case page = "This page"
  case project = "Project"
  var id: String { rawValue }
}

/// The harness, model and effort the person had chosen before Auto moved a thread to another
/// harness that could run its place (AgentModel.route). It is kept with that thread: a new Auto
/// thread started from it goes back to them. Any harness the person picks clears it.
struct RoutedChoice: Codable, Equatable {
  var provider: Provider
  var model: String
  var effort: String
}

struct Conversation: Codable, Identifiable {
  var id: String
  var title: String
  var messages: [AgentMessage]
  var provider: Provider
  var mode: TaskMode
  var projectID: String?
  var remoteID: String?
  var scope: String
  var updatedAt: Date
  var autoRouting: Bool? = nil
  var model: String? = nil
  var effort: String? = nil
  var draft: String? = nil
  /// Plan mode for this thread ("Plan first, change nothing"); nil in older records means off.
  var plan: Bool? = nil
  /// The run permission mode (RunPermissionMode); nil means Supervised.
  var permission: String? = nil
  /// When a message was last added. `updatedAt` also moves when the thread is only opened;
  /// time-range clearing uses this. nil in older records, which count as old.
  var lastMessageAt: Date? = nil
  /// A project thread that also shares the current tab; nil in older records means off.
  var withPage: Bool? = nil
  /// The task's own git worktree (TaskWorktree), where its turns work.
  var worktree: String? = nil
  /// A chat from another app that this thread shows and follows (LinkedSessions.swift).
  var link: SessionLink? = nil
  var routedFrom: RoutedChoice? = nil
  /// One of Brok's own chats; nil in older records, which BrokChat's fallbacks decide.
  var brok: Bool? = nil
  /// This chat's session took in the person's mail, messages or Mac apps
  /// (BrowserModel.notePersonalRead): it is never offered Brok's computer again; a new chat
  /// starts unmarked. nil in older records means no.
  var readPersonal: Bool? = nil
  var tail: ThreadActivity.Tail {
    ThreadActivity.Tail(count: messages.count, lastID: messages.last?.id, lastText: messages.last?.text)
  }
}
