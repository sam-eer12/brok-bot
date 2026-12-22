import Foundation

/// Consent for one iMessage self-chat. Keep the destination and its consent in the same settings write.
public struct MessagesBridge: Codable, Equatable, Sendable {
  public static let key = "brok.connections.messagesBridge"
  public static let directPrefixes = ["iMessage;-;", "any;-;"]
  public static let defaultPrefix = "@brok"
  public static let replyPrefix = "Brok › "

  /// Extracts the participant handle from a direct chat GUID (`iMessage;-;<handle>` or macOS 15+ `any;-;<handle>`).
  /// Group chats (`;+;`) and other prefixes return nil.
  public static func directHandle(fromChatGUID guid: String) -> String? {
    guard let prefix = directPrefixes.first(where: { guid.hasPrefix($0) }) else { return nil }
    return String(guid.dropFirst(prefix.count))
  }
  public let chatGUID: String
  public let allowedHandles: [String]
  public let triggerPrefix: String
  public let route: AssistantRoute?
  public let acceptInboundAttachments: Bool

  public init?(
    chatGUID: String, selfHandle: String, triggerPrefix: String = Self.defaultPrefix,
    route: AssistantRoute? = nil, acceptInboundAttachments: Bool = false
  ) {
    self.chatGUID = chatGUID
    self.allowedHandles = [selfHandle]
    self.triggerPrefix = triggerPrefix
    self.route = route
    self.acceptInboundAttachments = acceptInboundAttachments
    guard isValid else { return nil }
  }

  /// A valid consent record is the on switch. Ordinary Messages grants must also still be present.
  public static func configuration(defaults: GateSettings = .shared) -> Self? {
    guard !defaults.unreadable, !defaults.saveFailed, Connections.readsMessages(defaults: defaults),
          let stored = defaults.dictionary(forKey: key),
          let data = try? JSONSerialization.data(withJSONObject: stored),
          let consent = try? JSONDecoder().decode(Self.self, from: data),
          consent.isValid,
          Connections.chosenChats(defaults: defaults).contains(consent.chatGUID)
    else { return nil }
    return consent
  }

  @discardableResult public static func save(_ consent: Self?, defaults: GateSettings = .shared) -> Bool {
    guard let consent else { return defaults.update(nil, forKey: key) }
    guard consent.isValid, Connections.readsMessages(defaults: defaults),
          Connections.chosenChats(defaults: defaults).contains(consent.chatGUID),
          let data = try? JSONEncoder().encode(consent),
          let record = try? JSONSerialization.jsonObject(with: data)
    else { return false }
    return defaults.update(record, forKey: key)
  }

  /// Outbound texts without a handle are normal in a direct chat. Any explicit handle must match.
  public func command(for row: MessagesStore.BridgeMessage) -> Command? {
    guard isValid, row.chatGUID == chatGUID, row.fromMe,
          row.handle.isEmpty || Self.normalizedHandle(row.handle) == Self.normalizedHandle(allowedHandles[0]),
          let text = row.text, !text.hasPrefix(Self.replyPrefix)
    else { return nil }
    if text == "/stop" { return .stop }
    guard text.hasPrefix(triggerPrefix) else { return nil }
    let rest = text.dropFirst(triggerPrefix.count)
    guard rest.first?.isWhitespace == true else { return nil }
    let prompt = rest.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !prompt.isEmpty else { return nil }
    if prompt == "/stop" { return .stop }
    return .prompt(prompt)
  }

  public enum Command: Equatable, Sendable {
    case prompt(String)
    case stop
  }

  /// Phone numbers must match all digits. The general Messages tool also accepts suffix matches.
  public static func normalizedHandle(_ value: String) -> String? {
    guard value.utf8.count <= 254, !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
          let handle = try? Connections.handle(value) else { return nil }
    return handle.lowercased()
  }

  private var isValid: Bool {
    guard chatGUID.utf8.count <= 300,
          !chatGUID.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
          let guidHandle = Self.directHandle(fromChatGUID: chatGUID),
          allowedHandles.count == 1, let handle = Self.normalizedHandle(allowedHandles[0]),
          Self.normalizedHandle(guidHandle) == handle
    else { return false }
    return triggerPrefix.range(of: #"^[@/][A-Za-z][A-Za-z0-9_-]{0,30}$"#, options: .regularExpression)
      == triggerPrefix.startIndex..<triggerPrefix.endIndex
  }
}
