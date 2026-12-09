import Foundation

public enum AgentEngineKind: String, Codable, CaseIterable, Sendable, Equatable {
  case brokNativeBYOK
  case openCodeACP
  case antigravityACP
}

public struct AgentProfile: Codable, Equatable, Identifiable, Sendable {
  public var id: String
  public var name: String
  public var persona: String
  public var systemInstructions: String
  public var isPrimary: Bool
  public var engine: AgentEngineKind
  public var modelSelection: ModelSelection?
  public var autonomyMode: AutonomyMode
  public var teamID: String?
  public var allowedToolNames: [String]?

  public init(
    id: String,
    name: String,
    persona: String,
    systemInstructions: String,
    isPrimary: Bool = false,
    engine: AgentEngineKind = .brokNativeBYOK,
    modelSelection: ModelSelection? = nil,
    autonomyMode: AutonomyMode = .smartTrust,
    teamID: String? = nil,
    allowedToolNames: [String]? = nil
  ) {
    self.id = id
    self.name = name
    self.persona = persona
    self.systemInstructions = systemInstructions
    self.isPrimary = isPrimary
    self.engine = engine
    self.modelSelection = modelSelection
    self.autonomyMode = autonomyMode
    self.teamID = teamID
    self.allowedToolNames = allowedToolNames
  }

  public static let brokMain = AgentProfile(
    id: "brok-main",
    name: "Brok",
    persona: "Primary personal assistant and multi-agent coordinator",
    systemInstructions: "You are Brok, a fast, privacy-first personal AI assistant on macOS. Coordinate tasks directly, delegate complex subwork cleanly, and respect owner trust boundaries.",
    isPrimary: true,
    engine: .brokNativeBYOK,
    autonomyMode: .smartTrust
  )
}

public struct AgentTeam: Codable, Equatable, Identifiable, Sendable {
  public var id: String
  public var name: String
  public var coordinatorAgentID: String
  public var memberAgentIDs: [String]
  public var workspacePath: String?

  public init(
    id: String = UUID().uuidString,
    name: String,
    coordinatorAgentID: String = AgentProfile.brokMain.id,
    memberAgentIDs: [String],
    workspacePath: String? = nil
  ) {
    self.id = id
    self.name = name
    self.coordinatorAgentID = coordinatorAgentID
    self.memberAgentIDs = memberAgentIDs
    self.workspacePath = workspacePath
  }
}

public actor AgentRegistry {
  private var agents: [String: AgentProfile]
  private var teams: [String: AgentTeam]

  public init(seedPrimaryBrok: Bool = true) {
    if seedPrimaryBrok {
      self.agents = [AgentProfile.brokMain.id: AgentProfile.brokMain]
    } else {
      self.agents = [:]
    }
    self.teams = [:]
  }

  public func allAgents() -> [AgentProfile] {
    agents.values.sorted { lhs, rhs in
      if lhs.isPrimary != rhs.isPrimary { return lhs.isPrimary }
      return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
    }
  }

  public func agent(id: String) -> AgentProfile? {
    agents[id]
  }

  public func upsertAgent(_ profile: AgentProfile) {
    agents[profile.id] = profile
  }

  public func deleteAgent(id: String) -> Bool {
    guard agents[id]?.isPrimary != true else { return false }
    return agents.removeValue(forKey: id) != nil
  }

  public func allTeams() -> [AgentTeam] {
    teams.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
  }

  public func team(id: String) -> AgentTeam? {
    teams[id]
  }

  public func upsertTeam(_ team: AgentTeam) {
    teams[team.id] = team
  }

  public func deleteTeam(id: String) -> Bool {
    teams.removeValue(forKey: id) != nil
  }
}
