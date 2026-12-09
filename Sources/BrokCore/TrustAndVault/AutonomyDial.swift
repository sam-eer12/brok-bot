import Foundation

public enum AutonomyMode: String, Codable, CaseIterable, Sendable, Equatable {
  case smartTrust
  case allowAll
  case askEveryStep
}

/// Risk classification of a tool invocation for the deterministic Trust Gate.
public enum ToolActionRisk: String, Codable, CaseIterable, Sendable, Equatable {
  /// Safe local/memory/web reads and isolated sandbox inspection.
  case readOnly
  /// Isolated Linux/macOS VM or Docker sandbox commands with mediated network.
  case sandboxedCompute
  /// External commits or sensitive state changes: sending email/iMessage, calendar writes,
  /// host Mac UI control, Vault credential fill, settings edits.
  case externalCommit
  /// Financial payment actions or destructive host file deletions outside granted folders.
  case paymentOrDestructiveHost
}
