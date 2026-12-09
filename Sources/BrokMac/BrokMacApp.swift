import BrokCore
import BrokUI
import SwiftUI

@main
struct BrokMacApp: App {
  @State private var appState: BrokAppState
  @Environment(\.openWindow) private var openWindow

  init() {
    let resolvedState: BrokAppState
    if let built = try? BrokAppState.makeLocalDefault(paths: .defaultPaths, showOnboarding: false) {
      resolvedState = built
    } else {
      // Fallback in-memory runtime if disk initialization encounters a permission issue
      resolvedState = (try? BrokAppState.makeLocalDefault(inMemoryForTesting: true, showOnboarding: true))
        ?? BrokAppState(runtime: UnconfiguredFallbackRuntime())
    }
    _appState = State(initialValue: resolvedState)
  }

  var body: some Scene {
    WindowGroup("Brok Bot") {
      BrokRootView(state: appState)
        .frame(minWidth: 920, minHeight: 620)
    }
    .commands {
      CommandGroup(after: .appVisibility) {
        Button("Quick Bar") {
          openWindow(id: "brok-quick-bar")
        }
        .keyboardShortcut("e", modifiers: .command)

        Button("Stop Active Turn") {
          Task { await appState.stopActiveTurn() }
        }
        .keyboardShortcut(".", modifiers: .command)
        .disabled(appState.activeTurnID == nil)
      }
    }

    Window("Brok Quick Bar", id: "brok-quick-bar") {
      QuickBarView(state: appState)
    }
    .windowResizability(.contentSize)

    MenuBarExtra {
      Button("Open Brok Bot") {
        NSApp.activate(ignoringOtherApps: true)
      }
      Button("Quick Bar (⌘E)") {
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "brok-quick-bar")
      }
      Divider()
      Text(appState.activeTurnID == nil ? "Status: Idle" : "Status: Working")
      if !appState.pendingApprovals.isEmpty {
        Text("Needs Approval: \(appState.pendingApprovals.count)")
      }
      Divider()
      Button("Quit Brok Bot") {
        NSApp.terminate(nil)
      }
      .keyboardShortcut("q", modifiers: .command)
    } label: {
      Label(
        "Brok",
        systemImage: appState.pendingApprovals.isEmpty
          ? (appState.activeTurnID == nil ? "sparkles" : "bolt.circle.fill")
          : "exclamationmark.shield.fill"
      )
    }
  }
}

private actor UnconfiguredFallbackRuntime: RuntimeBackendPort {
  nonisolated let kind: RuntimeLocationKind = .localMac
  nonisolated func events(for filter: EventSubscription) -> AsyncThrowingStream<RuntimeWireEvent, Error> {
    AsyncThrowingStream { $0.finish() }
  }
  func submitTurn(_ submission: TurnSubmission) async throws -> TurnReceipt {
    TurnReceipt(turnID: submission.turnID, threadID: submission.threadID, sessionID: submission.sessionID, fenceToken: 1, acceptedAtMs: 0)
  }
  func steerTurn(turnID: String, text: String) async throws -> SteerOutcome { .handedBack(text) }
  func stopTurn(turnID: String) async throws {}
  func resolveApproval(approvalID: String, decision: ApprovalDecision) async throws {}
  func listAgentsAndTeams() async throws -> AgentWorkspaceSnapshot {
    AgentWorkspaceSnapshot(agents: [.brokMain], teams: [], schedules: [], activeTurnIDs: [])
  }
  func mutateSchedule(_ mutation: ScheduleMutation) async throws {}
}
