import CryptoKit
import Foundation

public enum TrustEvaluation: Equatable, Sendable {
  case allow
  case requireApproval(ApprovalRequest)
  case deny(String)
}

public struct ApprovalRequest: Codable, Equatable, Sendable {
  public var approvalID: String
  public var turnID: String
  public var agentID: String
  public var toolName: String
  public var digest: String
  public var summary: String
  public var risk: ToolActionRisk

  public init(
    approvalID: String = UUID().uuidString,
    turnID: String,
    agentID: String,
    toolName: String,
    digest: String,
    summary: String,
    risk: ToolActionRisk
  ) {
    self.approvalID = approvalID
    self.turnID = turnID
    self.agentID = agentID
    self.toolName = toolName
    self.digest = digest
    self.summary = summary
    self.risk = risk
  }
}

public enum ApprovalWaitError: Error, LocalizedError, Sendable, Equatable {
  case cancelled
  case timedOut
  case duplicate

  public var errorDescription: String? {
    switch self {
    case .cancelled: return "Approval waiter was cancelled."
    case .timedOut: return "Approval request timed out."
    case .duplicate: return "This approval ID has already been used."
    }
  }
}

/// Deterministic Trust Gate enforcing Nod's safety invariants:
/// 1. Approvals bind via SHA-256 to `toolName + canonicalJSON(arguments)`.
/// 2. Confirmations are single-use (`consumeApproval` burns the token).
/// 3. Untrusted external content can never satisfy owner-intent checks.
/// 4. Once an external side-effect starts, `markUncertainSideEffect` blocks automatic retry.
public actor ApprovalGate {
  private struct IssuedApproval {
    let digest: String
    let turnID: String
    let expiresAt: ContinuousClock.Instant
  }

  private struct PendingWaiter {
    let request: ApprovalRequest
    let continuation: CheckedContinuation<ApprovalDecision, Error>
    let expiresAt: ContinuousClock.Instant
    let timer: Task<Void, Never>
  }

  private var issued: [String: IssuedApproval] = [:]
  private var waiters: [String: PendingWaiter] = [:]
  private var closed: [String: ContinuousClock.Instant] = [:]
  private var uncertainCalls: Set<String> = []
  private let clock = ContinuousClock()
  private static let tokenLifetime: Duration = .seconds(108)

  public init() {}

  public static func actionDigest(toolName: String, arguments: JSONValue) throws -> String {
    let canonical = try arguments.canonicalJSONString()
    let payload = Data((toolName + "\n" + canonical).utf8)
    let hash = SHA256.hash(data: payload)
    return hash.map { String(format: "%02x", $0) }.joined()
  }

  public func evaluate(
    turnID: String,
    agentID: String,
    toolName: String,
    arguments: JSONValue,
    risk: ToolActionRisk,
    autonomy: AutonomyMode,
    hasTrustedOwnerIntent: Bool,
    summary: String? = nil
  ) throws -> TrustEvaluation {
    // Untrusted external payloads can never trigger autonomous external commits.
    if !hasTrustedOwnerIntent && (risk == .externalCommit || risk == .paymentOrDestructiveHost) {
      let digest = try Self.actionDigest(toolName: toolName, arguments: arguments)
      return .requireApproval(ApprovalRequest(
        turnID: turnID,
        agentID: agentID,
        toolName: toolName,
        digest: digest,
        summary: summary ?? "External action \(toolName) originated without verified owner intent.",
        risk: risk
      ))
    }

    let requiresApproval: Bool
    switch autonomy {
    case .smartTrust:
      requiresApproval = (risk == .externalCommit || risk == .paymentOrDestructiveHost)
    case .allowAll:
      requiresApproval = (risk == .paymentOrDestructiveHost)
    case .askEveryStep:
      requiresApproval = (risk != .readOnly)
    }

    guard requiresApproval else {
      return .allow
    }

    let digest = try Self.actionDigest(toolName: toolName, arguments: arguments)
    return .requireApproval(ApprovalRequest(
      turnID: turnID,
      agentID: agentID,
      toolName: toolName,
      digest: digest,
      summary: summary ?? "Approve \(toolName)",
      risk: risk
    ))
  }

  /// Waits for the UI until the deadline or until Stop cancels the turn.
  public func requestAndWait(
    _ request: ApprovalRequest,
    timeout: Duration = .seconds(108),
    onPrompt: @escaping @Sendable (ApprovalRequest) async -> Void
  ) async throws -> Bool {
    try Task.checkCancellation()
    let now = clock.now
    prune(at: now)
    let id = request.approvalID
    guard waiters[id] == nil, issued[id] == nil, closed[id] == nil else { throw ApprovalWaitError.duplicate }
    guard timeout > .zero else { throw ApprovalWaitError.timedOut }
    let deadline = now.advanced(by: timeout)
    let decision: ApprovalDecision = try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let timer = Task { [weak self, clock] in
          do { try await clock.sleep(until: deadline) } catch { return }
          await self?.timeoutWaiter(id, deadline: deadline)
        }
        waiters[id] = PendingWaiter(request: request, continuation: continuation, expiresAt: deadline, timer: timer)
        Task { await onPrompt(request) }
      }
    } onCancel: {
      Task { await self.cancelWaiter(id, deadline: deadline) }
    }
    try Task.checkCancellation()
    // The waiter owns the original request. Resolve removes the waiter before resuming it.
    return decision == .approveOnce
  }

  public func resolve(approvalID: String, decision: ApprovalDecision) {
    guard let pending = closeWaiter(approvalID) else { return }
    guard clock.now < pending.expiresAt else {
      pending.continuation.resume(throwing: ApprovalWaitError.timedOut)
      return
    }
    pending.continuation.resume(returning: decision)
  }

  /// Registers a pre-issued single-use approval token (useful for synchronous verification tests).
  public func issueApproval(approvalID: String, turnID: String, digest: String) {
    let now = clock.now
    prune(at: now)
    guard waiters[approvalID] == nil, issued[approvalID] == nil, closed[approvalID] == nil else { return }
    issued[approvalID] = IssuedApproval(digest: digest, turnID: turnID, expiresAt: now.advanced(by: Self.tokenLifetime))
  }

  /// Consumes a single-use approval for the exact action and turn.
  public func consumeApproval(approvalID: String, turnID: String, expectedDigest: String) -> Bool {
    let now = clock.now
    prune(at: now)
    guard !Task.isCancelled, let record = issued[approvalID], record.turnID == turnID,
          record.digest == expectedDigest else { return false }
    issued.removeValue(forKey: approvalID)
    closed[approvalID] = record.expiresAt
    return true
  }

  public func cancelWaiter(approvalID: String) {
    closeWaiter(approvalID)?.continuation.resume(throwing: ApprovalWaitError.cancelled)
  }

  private func cancelWaiter(_ id: String, deadline: ContinuousClock.Instant) {
    guard waiters[id]?.expiresAt == deadline else { return }
    cancelWaiter(approvalID: id)
  }

  private func timeoutWaiter(_ id: String, deadline: ContinuousClock.Instant) {
    guard waiters[id]?.expiresAt == deadline else { return }
    closeWaiter(id)?.continuation.resume(throwing: ApprovalWaitError.timedOut)
  }

  private func closeWaiter(_ id: String) -> PendingWaiter? {
    guard let pending = waiters.removeValue(forKey: id) else { return nil }
    pending.timer.cancel()
    closed[id] = clock.now.advanced(by: Self.tokenLifetime)
    return pending
  }

  private func prune(at now: ContinuousClock.Instant) {
    issued = issued.filter { $0.value.expiresAt > now }
    closed = closed.filter { $0.value > now }
  }

  public func cancelAllWaiters(forTurnID turnID: String) {
    let matchingIDs = waiters.compactMap { $0.value.request.turnID == turnID ? $0.key : nil }
    for id in matchingIDs {
      cancelWaiter(approvalID: id)
    }
    let now = clock.now
    prune(at: now)
    for id in issued.compactMap({ $0.value.turnID == turnID ? $0.key : nil }) {
      closed[id] = issued.removeValue(forKey: id)?.expiresAt
    }
  }

  /// Marks a tool call as having started an external side effect so transport failures never auto-retry.
  public func markUncertainSideEffect(callID: String) {
    uncertainCalls.insert(callID)
  }

  public func isUncertainSideEffect(callID: String) -> Bool {
    uncertainCalls.contains(callID)
  }
}
