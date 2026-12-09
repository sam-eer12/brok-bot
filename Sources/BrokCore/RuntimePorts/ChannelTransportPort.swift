import Foundation

/// Reserved for the v2 24/7 Cloud Daemon messaging adapters (Telegram, WhatsApp, Slack, Discord).
public enum ChannelKind: String, Sendable, Codable, CaseIterable, Equatable {
  case telegram
  case whatsapp
  case slack
  case discord
}

public struct InboundChannelMessage: Sendable, Codable, Equatable {
  public var channel: ChannelKind
  public var externalMessageID: String
  public var senderID: String
  public var threadID: String
  public var text: String
  public var receivedAtMs: Int64

  public init(
    channel: ChannelKind,
    externalMessageID: String,
    senderID: String,
    threadID: String,
    text: String,
    receivedAtMs: Int64
  ) {
    self.channel = channel
    self.externalMessageID = externalMessageID
    self.senderID = senderID
    self.threadID = threadID
    self.text = text
    self.receivedAtMs = receivedAtMs
  }
}

public struct OutboundChannelMessage: Sendable, Codable, Equatable {
  public var channel: ChannelKind
  public var threadID: String
  public var text: String
  public var replyToExternalID: String?

  public init(
    channel: ChannelKind,
    threadID: String,
    text: String,
    replyToExternalID: String? = nil
  ) {
    self.channel = channel
    self.threadID = threadID
    self.text = text
    self.replyToExternalID = replyToExternalID
  }
}

/// Future v2 cloud seam for external messaging webhooks & bots.
public protocol ChannelTransportPort: Sendable {
  var channel: ChannelKind { get }
  func inboundMessages() -> AsyncThrowingStream<InboundChannelMessage, Error>
  func send(_ message: OutboundChannelMessage) async throws
}
