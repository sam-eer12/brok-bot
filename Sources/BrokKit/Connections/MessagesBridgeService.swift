import Foundation

/// Receives messages from one consented chat. The macOS lifecycle supplies wakeups and the
/// dispatcher supplies a consumer. Neither account discovery nor this receiver sends anything.
public actor MessagesBridgeService {
  public struct Admission: Equatable, Sendable {
    public let messageGUID: String
    public let command: MessagesBridge.Command
  }

  private let ledger: WorkLedger
  private var reader: MessagesStore.BridgeReader?
  private var consent: MessagesBridge?
  private var cursor: Int64 = 0

  public init(ledger: WorkLedger) {
    self.ledger = ledger
  }

  public func start(at path: String, consent: MessagesBridge) throws {
    stop()
    let reader = try MessagesStore.BridgeReader(at: path)
    cursor = try reader.currentMaxRowID(for: consent)
    self.reader = reader
    self.consent = consent
  }

  public func stop() {
    reader = nil
    consent = nil
    cursor = 0
  }

  /// Reads at most one page and hands back one command. Ledger failures leave that row unread.
  public func next(now: Date = Date()) throws -> Admission? {
    guard let reader, let consent else { return nil }
    let rows = try reader.messagesSince(cursor, for: consent)
    // The ledger needs a stable quota owner, but it should not hold the user's iMessage address.
    let owner = TurnAttachments.digest(Data(consent.chatGUID.utf8))
    for row in rows {
      if let command = consent.command(for: row), let guid = UUID(uuidString: row.guid)?.uuidString.lowercased(),
         try ledger.admitMessage(owner: owner, guid: guid, rowID: row.rowID, stop: command == .stop, now: now) {
        cursor = row.rowID
        return Admission(messageGUID: guid, command: command)
      }
      cursor = row.rowID
    }
    return nil
  }
}
