import Foundation

/// The person's own Mac and Brok's computer. An assistant uses them only when the person names
/// one with "@" in their message (`@Mac`, `@Computer`, `@Notes`…), or after the person allows it
/// on a card. The tools stay offered either way, so a turn's tool list never changes; Brok's host
/// asks before the first step (`BrowserModel.macUseGate`). The person's own tasks (the task
/// composer's Mac destination) are their explicit choice and are not asked.
public enum MacUse: String, CaseIterable, Codable, Sendable {
  /// Apps on the person's Mac: look at and act in any app, AppleScript, and runs on this Mac.
  case mac
  /// Brok's computer (ComputerTools): its own desktop, apart from the person's Mac.
  case computer
  case calendar, reminders, contacts, notes
  case mail, messages

  /// The word after "@" that names it.
  public var token: String {
    switch self {
    case .mac: return "Mac"
    case .computer: return "Computer"
    case .calendar: return "Calendar"
    case .reminders: return "Reminders"
    case .contacts: return "Contacts"
    case .notes: return "Notes"
    case .mail: return "Mail"
    case .messages: return "Messages"
    }
  }
  /// How cards and the "@" list name it.
  public var label: String {
    switch self {
    case .mac: return "Mac apps"
    case .computer: return "Brok's computer"
    case .calendar: return "Calendar"
    case .reminders: return "Reminders"
    case .contacts: return "Contacts"
    case .notes: return "Notes"
    case .mail: return "Mail"
    case .messages: return "Messages"
    }
  }
  /// The line under it in the "@" list.
  public var detail: String {
    switch self {
    case .mac: return "Look at and use the apps on your Mac"
    case .computer: return "Brok's own desktop, apart from your Mac"
    case .mail: return "The Mail app on your Mac"
    case .messages: return "The Messages app on your Mac"
    default: return "The \(label) app on your Mac"
    }
  }
  /// The draft's words for it: "@Notes".
  public var mention: String { "@" + token }

  /// `@Mac` stands for every app on the person's Mac (not Brok's computer); every other name
  /// stands for itself only.
  public func covers(_ other: MacUse) -> Bool { self == other || (self == .mac && other != .computer) }
  /// `use` is among what `granted` covers.
  public static func allows(_ use: MacUse, granted: Set<MacUse>) -> Bool { granted.contains { $0.covers(use) } }

  /// The tools that act on the person's Mac itself.
  public static let macTools: Set<String> = ["mac_script", "mac_observe", "mac_act", LocalExecution.toolName]

  /// The use a tool belongs to; nil for every other tool.
  public static func of(tool: String) -> MacUse? {
    if macTools.contains(tool) { return .mac }
    if ComputerTools.names.contains(tool) { return .computer }
    if let native = NativeConnection.of(tool: tool) {
      switch native {
      case .calendar: return .calendar
      case .reminders: return .reminders
      case .contacts: return .contacts
      case .notes: return .notes
      }
    }
    if Connections.toolNames.contains(tool) { return tool.hasPrefix("messages_") ? .messages : .mail }
    return nil
  }

  private static let aliases: [String: MacUse] = [
    "mymac": .mac, "macapps": .mac, "brokscomputer": .computer, "brokcomputer": .computer,
    "imessage": .messages, "reminder": .reminders, "contact": .contacts, "note": .notes,
  ]

  /// What `text` names with "@": "@Mac", "@notes" (any case), each a whole word that "@" starts.
  /// "@Macintosh" and "name@mac.com" name nothing.
  public static func named(in text: String) -> Set<MacUse> {
    var found = Set<MacUse>()
    let chars = Array(text)
    var i = 0
    while i < chars.count {
      defer { i += 1 }
      guard chars[i] == "@" else { continue }
      if i > 0, chars[i - 1].isLetter || chars[i - 1].isNumber || chars[i - 1] == "." || chars[i - 1] == "@" { continue }
      var j = i + 1
      var word = ""
      while j < chars.count, chars[j].isLetter || chars[j] == "'" || chars[j] == "’" {
        word.append(chars[j])
        j += 1
      }
      if j < chars.count, chars[j].isNumber || chars[j] == "_" { continue }
      let key = word.lowercased().filter { $0.isLetter }
      if let use = allCases.first(where: { $0.token.lowercased() == key }) ?? aliases[key] { found.insert(use) }
    }
    return found
  }

  // MARK: words

  /// The card before the first step in something the person did not name.
  public static func cardTitle(_ use: MacUse, assistant: String) -> String {
    use == .computer ? "\(assistant) wants to use Brok's computer" : "\(assistant) wants to use \(use.label) on your Mac"
  }
  public static func cardDetail(_ use: MacUse) -> String {
    "Your message didn't name it. Allow it for this request, or write \(use.mention) in a message to let \(use == .computer ? "an assistant use it" : "assistants use it") without asking."
  }
  /// Model-facing: the person said no on the card.
  public static func declined(_ use: MacUse) -> String {
    "The user didn't allow \(use.label) for this request, so nothing was done there. Don't try it again in this request: use a connected app (connected_app_tools) or another tool instead, or tell the user what you could not do and that they can name it with \(use.mention)."
  }
  /// Model-facing: nobody is there to answer the card.
  public static func unattended(_ use: MacUse) -> String {
    "\(use.label) needs the user to name it with \(use.mention) or allow it on a card, and nobody is there to answer one now. Nothing was done there; use a connected app instead, or leave it out and say so."
  }
  /// The line every assistant's turn reads, with what the person's message named.
  public static func promptLine(granted: Set<MacUse>) -> String {
    let named = allCases.filter { granted.contains($0) }.map(\.mention)
    let now = named.isEmpty
      ? "The user's message named none of them, so your first such step asks the user on a card."
      : "The user's message named \(named.joined(separator: ", ")), so those need no extra card."
    return "Mac apps (mac_* tools, Calendar, Reminders, Contacts, Notes, Mail and Messages tools, mac_run) and Brok's computer (computer_* tools) are used only when the user names them with @ (@Mac, @Computer, @Notes…). \(now) For the user's apps and accounts, use connected apps (connected_app_tools, connected_app_call) first; reach for the Mac only when no connected app can do it."
  }
}
