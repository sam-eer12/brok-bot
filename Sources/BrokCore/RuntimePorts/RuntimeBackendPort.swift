import Foundation

public enum RuntimeLocationKind: Sendable, Codable, Equatable {
  case localMac
  case remoteCloud(URL)
}

public struct EventSubscription: Sendable, Codable, Equatable {
  public var threadID: String?
  public var agentID: String?
  public var includeSwarmEvents: Bool

  public init(threadID: String? = nil, agentID: String? = nil, includeSwarmEvents: Bool = true) {
    self.threadID = threadID
    self.agentID = agentID
    self.includeSwarmEvents = includeSwarmEvents
  }
}

public struct TurnSubmission: Sendable, Codable, Equatable {
  public var turnID: String
  public var threadID: String
  public var sessionID: String
  public var agentID: String
  public var prompt: String
  public var background: Bool
  public var parentTurnID: String?
  public var workspacePath: String?
  public var connectionID: String?
  public var modelID: String?
  public var effort: String?
  public var hasTrustedOwnerIntent: Bool

  public init(
    turnID: String = UUID().uuidString,
    threadID: String,
    sessionID: String? = nil,
    agentID: String = "brok-main",
    prompt: String,
    background: Bool = false,
    parentTurnID: String? = nil,
    workspacePath: String? = nil,
    connectionID: String? = nil,
    modelID: String? = nil,
    effort: String? = nil,
    hasTrustedOwnerIntent: Bool = true
  ) {
    self.turnID = turnID
    self.threadID = threadID
    self.sessionID = sessionID ?? (background ? turnID : threadID)
    self.agentID = agentID
    self.prompt = prompt
    self.background = background
    self.parentTurnID = parentTurnID
    self.workspacePath = workspacePath
    self.connectionID = connectionID
    self.modelID = modelID
    self.effort = effort
    self.hasTrustedOwnerIntent = hasTrustedOwnerIntent
  }
}

public struct TurnReceipt: Sendable, Codable, Equatable {
  public var turnID: String
  public var threadID: String
  public var sessionID: String
  public var fenceToken: Int64
  public var acceptedAtMs: Int64

  public init(
    turnID: String,
    threadID: String,
    sessionID: String,
    fenceToken: Int64,
    acceptedAtMs: Int64
  ) {
    self.turnID = turnID
    self.threadID = threadID
    self.sessionID = sessionID
    self.fenceToken = fenceToken
    self.acceptedAtMs = acceptedAtMs
  }
}

public enum SteerOutcome: Sendable, Codable, Equatable {
  case accepted
  case handedBack(String)
}

public enum ApprovalDecision: Sendable, Codable, Equatable {
  case approveOnce
  case deny(reason: String?)
}

public struct ApprovalPromptPayload: Sendable, Codable, Equatable {
  public var approvalID: String
  public var turnID: String
  public var agentID: String
  public var toolName: String
  public var digest: String
  public var summary: String
  public var risk: String

  public init(
    approvalID: String,
    turnID: String,
    agentID: String,
    toolName: String,
    digest: String,
    summary: String,
    risk: String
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

public enum RuntimeWireEvent: Sendable, Codable, Equatable {
  case turnStarted(turnID: String, threadID: String, agentID: String, fenceToken: Int64)
  case textDelta(turnID: String, threadID: String, delta: String)
  case thinkingDelta(turnID: String, threadID: String, delta: String)
  case toolStarted(turnID: String, threadID: String, callID: String, toolName: String)
  case toolFinished(turnID: String, threadID: String, callID: String, toolName: String, succeeded: Bool)
  case approvalRequired(ApprovalPromptPayload)
  case approvalResolved(approvalID: String, approved: Bool)
  case swarmPosted(SwarmMessage)
  case turnCompleted(turnID: String, threadID: String, stopReason: String)
  case turnStopped(turnID: String, threadID: String, reason: String?)
  case turnFailed(turnID: String, threadID: String, error: String)
}

public struct AgentWorkspaceSnapshot: Sendable, Codable, Equatable {
  public var agents: [AgentProfile]
  public var teams: [AgentTeam]
  public var schedules: [ScheduleDefinition]
  public var activeTurnIDs: [String]

  public init(
    agents: [AgentProfile],
    teams: [AgentTeam],
    schedules: [ScheduleDefinition],
    activeTurnIDs: [String]
  ) {
    self.agents = agents
    self.teams = teams
    self.schedules = schedules
    self.activeTurnIDs = activeTurnIDs
  }
}

public enum ScheduleMutation: Sendable, Codable, Equatable {
  case upsert(ScheduleDefinition)
  case setEnabled(id: String, enabled: Bool)
  case delete(id: String)
}

/// SEAM 1: Decouples macOS UI from where the orchestrator lives (In-Process Mac vs. 24/7 Cloud Server).
public protocol RuntimeBackendPort: Sendable {
  var kind: RuntimeLocationKind { get }
  func events(for filter: EventSubscription) -> AsyncThrowingStream<RuntimeWireEvent, Error>
  func submitTurn(_ submission: TurnSubmission) async throws -> TurnReceipt
  func steerTurn(turnID: String, text: String) async throws -> SteerOutcome
  func stopTurn(turnID: String) async throws
  func resolveApproval(approvalID: String, decision: ApprovalDecision) async throws
  func listAgentsAndTeams() async throws -> AgentWorkspaceSnapshot
  func mutateSchedule(_ mutation: ScheduleMutation) async throws
}
