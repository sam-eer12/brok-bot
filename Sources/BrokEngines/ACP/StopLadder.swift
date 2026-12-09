import Darwin
import Foundation

public enum StopStep: Sendable, Equatable {
  case closeInput
  case wait(Duration)
  case termGroup
  case killGroup
}

public protocol HostedProcessPort: Sendable {
  var groupAlive: Bool { get }
  func closeInput()
  func signalGroup(_ signal: Int32)
}

/// Process-group termination ladder: close stdin -> wait 500ms -> SIGTERM group -> wait 1500ms -> SIGKILL group.
/// Stops early as soon as `process.groupAlive` becomes false.
public enum StopLadder {
  public typealias Sleep = @Sendable (Duration) async -> Void

  public static let standard: [StopStep] = [
    .closeInput,
    .wait(.milliseconds(500)),
    .termGroup,
    .wait(.milliseconds(1500)),
    .killGroup,
  ]

  public static func run(
    _ steps: [StopStep] = standard,
    on process: any HostedProcessPort,
    sleep: Sleep = { try? await Task.sleep(for: $0) }
  ) async {
    for step in steps {
      if step != .closeInput, !process.groupAlive {
        return
      }
      switch step {
      case .closeInput:
        process.closeInput()
      case .wait(let duration):
        await sleep(duration)
      case .termGroup:
        process.signalGroup(SIGTERM)
      case .killGroup:
        process.signalGroup(SIGKILL)
      }
    }
  }
}
