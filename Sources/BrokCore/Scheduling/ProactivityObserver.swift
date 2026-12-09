import Foundation

public struct ProactiveObservation: Equatable, Sendable {
  public var sourceID: String
  public var itemID: String
  public var summary: String
  public var suggestedPrompt: String
  public var targetAgentID: String

  public init(
    sourceID: String,
    itemID: String,
    summary: String,
    suggestedPrompt: String,
    targetAgentID: String = AgentProfile.brokMain.id
  ) {
    self.sourceID = sourceID
    self.itemID = itemID
    self.summary = summary
    self.suggestedPrompt = suggestedPrompt
    self.targetAgentID = targetAgentID
  }
}

/// Read-only source polled by `ProactivityObserver`. Implementations must NOT perform
/// external side effects during `pollNewObservations()`.
public protocol ProactivitySource: Sendable {
  var id: String { get }
  func pollNewObservations() async throws -> [ProactiveObservation]
}

/// Polls registered read-only app sources and enqueues Trust-gated `.proposal` rows
/// into `WorkLedger` without performing any unauthorized external writes.
public actor ProactivityObserver {
  private var sources: [String: any ProactivitySource] = [:]
  private var seenDedupeKeys: Set<String> = []

  public init() {}

  public func registerSource(_ source: any ProactivitySource) {
    sources[source.id] = source
  }

  public func unregisterSource(id: String) {
    sources.removeValue(forKey: id)
  }

  @discardableResult
  public func pollOnce(
    workLedger: WorkLedger,
    nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
  ) async throws -> [WorkLedger.Row] {
    var created: [WorkLedger.Row] = []
    for source in sources.values {
      let observations = try await source.pollNewObservations()
      for obs in observations {
        let dedupeKey = "proactive:\(obs.sourceID):\(obs.itemID)"
        guard !seenDedupeKeys.contains(dedupeKey) else { continue }
        seenDedupeKeys.insert(dedupeKey)

        let payloadDict: [String: String] = [
          "source": obs.sourceID,
          "item_id": obs.itemID,
          "summary": obs.summary,
          "prompt": obs.suggestedPrompt,
        ]
        let payloadData = try JSONEncoder().encode(payloadDict)
        let payloadJSON = String(decoding: payloadData, as: UTF8.self)

        let result = try await workLedger.enqueue(
          kind: .proposal,
          owner: obs.targetAgentID,
          dedupeKey: dedupeKey,
          payload: payloadJSON,
          dueAtMs: nowMs,
          nowMs: nowMs
        )
        if result.isNew {
          created.append(result.row)
        }
      }
    }
    return created
  }
}
