import BrokKit
import Foundation

/// Mac apps and Brok's computer, asked first (MacUse): an assistant's work uses them only when
/// the person's message named them with "@", or after the person allowed them on a card for that
/// request. Hand-offs and the tasks an assistant starts follow the chat the person wrote in.
extension RelayOrchestrator {
  /// The person sent a message in `chat`: what it named replaces what an earlier one named or a
  /// card allowed, and the declines start over.
  func noteMacUses(_ named: Set<MacUse>, in chat: String) {
    macGrants[chat] = named.isEmpty ? nil : named
    macDeclines[chat] = nil
  }
  /// What work for `chat` may use now without asking.
  func macUses(in chat: String) -> Set<MacUse> { macGrants[chat] ?? [] }
  /// The person allowed `use` on a card: the rest of this request uses it without asking again.
  func allowMacUse(_ use: MacUse, in chat: String) { macGrants[chat, default: []].insert(use) }
  func declineMacUse(_ use: MacUse, in chat: String) { macDeclines[chat, default: []].insert(use) }
  func declinedMacUse(_ use: MacUse, in chat: String) -> Bool { macDeclines[chat]?.contains(use) == true }

  /// The chat the person wrote in for the work task `id` does: Brok's own chat, the chat a task it
  /// started belongs to, or the chat where a hand-off (the first of its chain) was asked.
  func requestChat(forTask id: String, browser: BrowserModel) -> String? {
    guard let run = agent.hub.runs.last(where: { $0.taskID == id }) else { return browser.threadID(forTask: id) }
    let thread = run.spec.threadID
    if run.spec.initiator == .handoff,
      let record = openHandoff(thread: thread) ?? handoffLedger.records.last(where: { $0.threadID == thread })
    {
      let root = record.rootID.flatMap { rootID in handoffLedger.records.first { $0.id == rootID } } ?? record
      return root.askedIn
    }
    return child(thread)?.chatID ?? thread
  }

  /// A hand-off's run on `thread` may use `place`: its seat's reach, as its host checks per call.
  func handoffAllows(_ place: AssistantPlace, thread: String) -> Bool {
    guard let record = openHandoff(thread: thread) else { return false }
    return seatReach(record, target: profile(id: record.to)).scope.allows(place)
  }
}

extension MacUse {
  /// What the "@" lists offer now: the person's Mac always, Brok's computer while its switch is on,
  /// and each Mac connection the person turned on (Marketplace › On this Mac).
  @MainActor static var available: [MacUse] {
    var uses: [MacUse] = [.mac]
    if ComputerPolicy.isEnabled() { uses.append(.computer) }
    let native: [(NativeConnection, MacUse)] = [(.calendar, .calendar), (.reminders, .reminders), (.contacts, .contacts), (.notes, .notes)]
    for (connection, use) in native where connection.isOn() { uses.append(use) }
    if Connections.isOn(.mail) { uses.append(.mail) }
    if Connections.isOn(.messages) { uses.append(.messages) }
    return uses
  }
  /// Its glyph in the "@" lists.
  var symbol: String {
    switch self {
    case .mac: return "macbook"
    case .computer: return "desktopcomputer"
    case .calendar: return "calendar"
    case .reminders: return "checklist"
    case .contacts: return "person.crop.circle"
    case .notes: return "note.text"
    case .mail: return "envelope"
    case .messages: return "message"
    }
  }
}

extension BrowserModel {
  /// Task `id` is a hand-off's own run.
  func isHandoffTask(_ id: String) -> Bool {
    agentTabs.hub?.runs.contains { $0.taskID == id && $0.spec.initiator == .handoff } == true
  }

  /// Before a step in `use` for an assistant's work: what the person's message named goes ahead;
  /// anything else asks the person once for this request, and a no, or nobody there, refuses it.
  /// The person's own tasks (the task composer's Mac destination) are their choice: never asked.
  func macUseGate(_ use: MacUse, taskID id: String) async throws {
    guard let relay = RelayOrchestrator.shared else { return }
    let assistant = taskAssistant(id)
    guard assistant != nil || relayTask(id, tasks[id]) != nil else { return }
    let chat = relay.requestChat(forTask: id, browser: self) ?? threadID(forTask: id)
    if let chat, MacUse.allows(use, granted: relay.macUses(in: chat)) { return }
    if let chat, relay.declinedMacUse(use, in: chat) { throw BrokError.invalid(MacUse.declined(use)) }
    guard !isUnattended(task: id) else { throw BrokError.invalid(MacUse.unattended(use)) }
    let name = assistant?.profile.name ?? relay.team.activeName
    let answer = await relay.confirmAnswer(
      MacUse.cardTitle(use, assistant: name), MacUse.cardDetail(use), button: "Allow", decline: "Don't allow",
      thread: chat)
    guard answer == .yes else {
      if let chat, answer == .no { relay.declineMacUse(use, in: chat) }
      throw BrokError.invalid(MacUse.declined(use))
    }
    if let chat { relay.allowMacUse(use, in: chat) }
  }
}
