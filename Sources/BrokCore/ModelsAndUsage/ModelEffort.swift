import Foundation

public enum ModelEffort: String, Codable, CaseIterable, Sendable, Equatable, Comparable {
  case off
  case minimal
  case low
  case medium
  case high
  case xhigh
  case max

  public var rank: Int {
    switch self {
    case .off: return 0
    case .minimal: return 1
    case .low: return 2
    case .medium: return 3
    case .high: return 4
    case .xhigh: return 5
    case .max: return 6
    }
  }

  public static func < (lhs: ModelEffort, rhs: ModelEffort) -> Bool {
    lhs.rank < rhs.rank
  }

  /// Picks the lightest supported effort suitable for background/helper tasks.
  public static func lightestEffort(in supported: [ModelEffort]) -> ModelEffort? {
    let preferred: [ModelEffort] = [.off, .minimal, .low, .medium]
    return preferred.first { supported.contains($0) } ?? supported.min()
  }

  /// Picks `medium` when supported, else the first available effort.
  public static func checkEffort(in supported: [ModelEffort]) -> ModelEffort? {
    supported.contains(.medium) ? .medium : supported.first
  }

  /// Steps down toward a lighter effort (`low`, `medium`, `minimal`) when possible.
  public static func lighterEffort(in supported: [ModelEffort], current: ModelEffort) -> ModelEffort? {
    let target = supported.first { $0 == .low }
      ?? supported.first { $0 == .medium }
      ?? supported.first { $0 == .minimal }
    if let target, target.rank < current.rank {
      return target
    }
    return supported.contains(current) ? current : supported.first
  }

  /// Clamps a saved effort to what a model supports without failing the turn.
  public static func clamp(_ requested: ModelEffort, supported: [ModelEffort]) -> ModelEffort {
    guard !supported.isEmpty else { return .off }
    if supported.contains(requested) { return requested }
    let lowerOrEqual = supported.filter { $0.rank <= requested.rank }.max()
    return lowerOrEqual ?? supported.min() ?? .off
  }
}

public struct ModelPricingTier: Codable, Equatable, Sendable {
  public var inputTokensAbove: Int
  public var inputPerMillion: Double
  public var outputPerMillion: Double
  public var cacheReadPerMillion: Double?
  public var cacheWritePerMillion: Double?

  public init(
    inputTokensAbove: Int,
    inputPerMillion: Double,
    outputPerMillion: Double,
    cacheReadPerMillion: Double? = nil,
    cacheWritePerMillion: Double? = nil
  ) {
    self.inputTokensAbove = inputTokensAbove
    self.inputPerMillion = inputPerMillion
    self.outputPerMillion = outputPerMillion
    self.cacheReadPerMillion = cacheReadPerMillion
    self.cacheWritePerMillion = cacheWritePerMillion
  }
}

/// Pricing expressed in USD per 1,000,000 tokens (matching models.dev convention).
public struct ModelPricing: Codable, Equatable, Sendable {
  public var inputPerMillion: Double
  public var outputPerMillion: Double
  public var cacheReadPerMillion: Double?
  public var cacheWritePerMillion: Double?
  public var longCacheWrites: Bool
  public var tiers: [ModelPricingTier]

  public init(
    inputPerMillion: Double,
    outputPerMillion: Double,
    cacheReadPerMillion: Double? = nil,
    cacheWritePerMillion: Double? = nil,
    longCacheWrites: Bool = false,
    tiers: [ModelPricingTier] = []
  ) {
    self.inputPerMillion = inputPerMillion
    self.outputPerMillion = outputPerMillion
    self.cacheReadPerMillion = cacheReadPerMillion
    self.cacheWritePerMillion = cacheWritePerMillion
    self.longCacheWrites = longCacheWrites
    self.tiers = tiers
  }
}

public struct ModelChoice: Codable, Equatable, Identifiable, Sendable {
  public var id: String
  public var name: String
  public var supportedEfforts: [ModelEffort]
  public var supportsImages: Bool
  public var contextWindow: Int
  public var pricing: ModelPricing?

  public init(
    id: String,
    name: String,
    supportedEfforts: [ModelEffort] = [.off, .low, .medium, .high],
    supportsImages: Bool = true,
    contextWindow: Int = 128_000,
    pricing: ModelPricing? = nil
  ) {
    self.id = id
    self.name = name
    self.supportedEfforts = supportedEfforts
    self.supportsImages = supportsImages
    self.contextWindow = contextWindow
    self.pricing = pricing
  }
}

public struct ModelSelection: Codable, Equatable, Sendable {
  public var connectionID: String
  public var modelID: String
  public var effort: ModelEffort

  public init(connectionID: String, modelID: String, effort: ModelEffort = .medium) {
    self.connectionID = connectionID
    self.modelID = modelID
    self.effort = effort
  }
}

public enum ModelLane: String, Codable, Sendable, Equatable {
  case schedule
  case background
}

public enum ModelRoute: Codable, Equatable, Sendable {
  case selection(ModelSelection)
  case helper
}

public enum WorkKind: String, Codable, Sendable, Equatable {
  case chat
  case schedule
  case background
}

public struct WorkModel: Equatable, Sendable {
  public enum Follows: String, Equatable, Sendable {
    case task
    case schedule
    case lane
    case helper
    case chat
  }

  public var selection: ModelSelection
  public var follows: Follows

  public init(selection: ModelSelection, follows: Follows) {
    self.selection = selection
    self.follows = follows
  }
}

public struct ModelRoutingConfig: Codable, Equatable, Sendable {
  public var activeConnectionIDs: Set<String>
  public var primarySelection: ModelSelection?
  public var helperSelection: ModelSelection?
  public var backupSelections: [ModelSelection]
  public var scheduleRoute: ModelRoute?
  public var backgroundRoute: ModelRoute?

  public init(
    activeConnectionIDs: Set<String> = [],
    primarySelection: ModelSelection? = nil,
    helperSelection: ModelSelection? = nil,
    backupSelections: [ModelSelection] = [],
    scheduleRoute: ModelRoute? = nil,
    backgroundRoute: ModelRoute? = nil
  ) {
    self.activeConnectionIDs = activeConnectionIDs
    self.primarySelection = primarySelection
    self.helperSelection = helperSelection
    self.backupSelections = backupSelections
    self.scheduleRoute = scheduleRoute
    self.backgroundRoute = backgroundRoute
  }

  public func routeModel(
    kind: WorkKind,
    taskOverride: ModelSelection? = nil,
    scheduleOverride: ModelSelection? = nil
  ) -> WorkModel? {
    func present(_ choice: ModelSelection?) -> ModelSelection? {
      guard let choice, activeConnectionIDs.contains(choice.connectionID) else { return nil }
      return choice
    }

    if let task = present(taskOverride) {
      return WorkModel(selection: task, follows: .task)
    }
    if kind == .schedule, let sched = present(scheduleOverride) {
      return WorkModel(selection: sched, follows: .schedule)
    }

    let laneRoute: ModelRoute? = switch kind {
    case .chat: nil
    case .schedule: scheduleRoute
    case .background: backgroundRoute
    }

    if let laneRoute {
      switch laneRoute {
      case .helper:
        if let helper = present(helperSelection) {
          return WorkModel(selection: helper, follows: .helper)
        }
      case .selection(let sel):
        if let verified = present(sel) {
          return WorkModel(selection: verified, follows: .lane)
        }
      }
    }

    if let primary = present(primarySelection) {
      return WorkModel(selection: primary, follows: .chat)
    }
    return nil
  }

  /// Ordered backup chain excluding the currently failing selection.
  public func backups(excluding primary: ModelSelection) -> [ModelSelection] {
    backupSelections.filter {
      activeConnectionIDs.contains($0.connectionID) && $0 != primary
    }
  }
}

public enum DefaultModelPricingCatalog {
  public static func pricing(for modelID: String) -> ModelPricing? {
    let lower = modelID.lowercased()
    if lower.contains("claude-sonnet-4") || lower.contains("claude-3-7-sonnet") {
      return ModelPricing(inputPerMillion: 3.0, outputPerMillion: 15.0, cacheReadPerMillion: 0.30, cacheWritePerMillion: 3.75, longCacheWrites: true)
    }
    if lower.contains("claude-opus-4") {
      return ModelPricing(inputPerMillion: 15.0, outputPerMillion: 75.0, cacheReadPerMillion: 1.50, cacheWritePerMillion: 18.75, longCacheWrites: true)
    }
    if lower.contains("claude-haiku") {
      return ModelPricing(inputPerMillion: 0.80, outputPerMillion: 4.0, cacheReadPerMillion: 0.08, cacheWritePerMillion: 1.0, longCacheWrites: true)
    }
    if lower.contains("gpt-4o-mini") {
      return ModelPricing(inputPerMillion: 0.15, outputPerMillion: 0.60, cacheReadPerMillion: 0.075)
    }
    if lower.contains("gpt-4o") || lower.contains("gpt-5") {
      return ModelPricing(inputPerMillion: 2.50, outputPerMillion: 10.0, cacheReadPerMillion: 1.25)
    }
    if lower.contains("grok-3-mini") {
      return ModelPricing(inputPerMillion: 0.30, outputPerMillion: 0.50, cacheReadPerMillion: 0.075)
    }
    if lower.contains("grok") {
      return ModelPricing(inputPerMillion: 3.0, outputPerMillion: 15.0, cacheReadPerMillion: 0.75)
    }
    if lower.contains("deepseek-chat") || lower.contains("deepseek-reasoner") {
      return ModelPricing(inputPerMillion: 0.27, outputPerMillion: 1.10, cacheReadPerMillion: 0.07)
    }
    return nil
  }
}
