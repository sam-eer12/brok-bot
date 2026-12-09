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

  public var errorDescription: String? {
    switch self {
    case .cancelled: return "Approval waiter was cancelled."
    case .timedOut: return "Approval request timed out."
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
    var consumed: Bool
  }

  private struct PendingWaiter {
    let request: ApprovalRequest
    let continuation: CheckedContinuation<ApprovalDecision, Error>
  }

  private var issued: [String: IssuedApproval] = [:]
  private var waiters: [String: PendingWaiter] = [:]
  private var uncertainCalls: Set<String> = []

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

  /// Suspends until the UI/owner resolves `request`, or `cancelWaiters` is invoked (e.g., on Stop).
  public func requestAndWait(
    _ request: ApprovalRequest,
    onPrompt: @escaping @Sendable (ApprovalRequest) async -> Void
  ) async throws -> Bool {
    let decision: ApprovalDecision = try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        waiters[request.approvalID] = PendingWaiter(request: request, continuation: continuation)
        Task { await onPrompt(request) }
      }
    } onCancel: {
      Task { await self.cancelWaiter(approvalID: request.approvalID) }
    }

    switch decision {
    case .approveOnce:
      return consumeApproval(approvalID: request.approvalID, expectedDigest: request.digest)
    case .deny:
      return false
    }
  }

  public func resolve(approvalID: String, decision: ApprovalDecision) {
    guard let pending = waiters.removeValue(forKey: approvalID) else { return }
    if case .approveOnce = decision {
      issued[approvalID] = IssuedApproval(
        digest: pending.request.digest,
        turnID: pending.request.turnID,
        consumed: false
      )
    }
    pending.continuation.resume(returning: decision)
  }

  /// Registers a pre-issued single-use approval token (useful for synchronous verification tests).
  public func issueApproval(approvalID: String, turnID: String, digest: String) {
    issued[approvalID] = IssuedApproval(digest: digest, turnID: turnID, consumed: false)
  }

  /// Consumes a single-use approval iff `expectedDigest` matches exactly.
  public func consumeApproval(approvalID: String, expectedDigest: String) -> Bool {
    guard var record = issued[approvalID], !record.consumed else {
      return false
    }
    guard record.digest == expectedDigest else {
      return false
    }
    record.consumed = true
    issued[approvalID] = record
    return true
  }

  public func cancelWaiter(approvalID: String) {
    if let pending = waiters.removeValue(forKey: approvalID) {
      pending.continuation.resume(throwing: ApprovalWaitError.cancelled)
    }
  }

  public func cancelAllWaiters(forTurnID turnID: String) {
    let matchingIDs = waiters.compactMap { $0.value.request.turnID == turnID ? $0.key : nil }
    for id in matchingIDs {
      cancelWaiter(approvalID: id)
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
