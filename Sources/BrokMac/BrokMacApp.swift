import AppKit
import BrokCore
import BrokUI
import SwiftUI

@main
struct BrokMacApp: App {
  @State private var appState: BrokAppState
  @State private var hotkeyManager = GlobalHotkeyManager()
  @State private var quickBarController: FloatingQuickBarController
  @State private var voicePillController: VoicePillPanelController
  @Environment(\.openWindow) private var openWindow

  init() {
    let resolvedState: BrokAppState
    if let built = try? BrokAppState.makeLocalDefault(paths: .defaultPaths, showOnboarding: false) {
      resolvedState = built
    } else {
      resolvedState = (try? BrokAppState.makeLocalDefault(inMemoryForTesting: true, showOnboarding: true))
        ?? BrokAppState(runtime: UnconfiguredFallbackRuntime())
    }
    _appState = State(initialValue: resolvedState)
    _quickBarController = State(initialValue: FloatingQuickBarController(state: resolvedState))
    _voicePillController = State(initialValue: VoicePillPanelController(state: resolvedState))
  }

  var body: some Scene {
    WindowGroup("Brok Bot") {
      BrokRootView(state: appState)
        .frame(minWidth: 960, minHeight: 640)
        .onAppear {
          hotkeyManager.registerCommandE { [quickBarController] in
            quickBarController.toggle()
          }
        }
    }
    .commands {
      // Standard App Menu additions (Check for Updates & Update Settings)
      CommandGroup(after: .appInfo) {
        Divider()
        Button("Check for Updates…") {
          Task { await appState.updateManager.checkForUpdates(userInitiated: true) }
        }
        Button("Update Settings…") {
          NSApp.activate(ignoringOtherApps: true)
          appState.openUpdateSettings()
        }
        if let pending = appState.updateManager.state.pendingRelease {
          Button(
            appState.updateManager.state.isReadyToInstall
              ? "Install & Relaunch \(pending.version.description)…"
              : "Download Brok Bot \(pending.version.description)…"
          ) {
            Task {
              await appState.updateManager.installAndRelaunch(
                activeTaskCount: appState.workspace.activeTurnIDs.count
              )
            }
          }
        }
      }

      CommandGroup(replacing: .appSettings) {
        Button("Settings…") {
          NSApp.activate(ignoringOtherApps: true)
          appState.selectedSection = .settings
        }
        .keyboardShortcut(",", modifiers: .command)
      }

      CommandGroup(after: .appVisibility) {
        Button("Quick Bar") {
          quickBarController.toggle()
        }
        .keyboardShortcut("e", modifiers: .command)

        Button("Toggle Sidebar") {
          appState.sidebarCollapsed.toggle()
        }
        .keyboardShortcut("\\", modifiers: .command)

        Button("Stop Everything") {
          Task { await appState.stopActiveTurn() }
        }
        .keyboardShortcut(".", modifiers: .command)
        .disabled(appState.activeTurnID == nil)
      }
    }

    Window("Brok Quick Bar", id: "brok-quick-bar") {
      QuickBarView(state: appState) {
        quickBarController.hide()
      }
    }
    .windowResizability(.contentSize)

    MenuBarExtra {
      Button("Open Brok Bot") {
        NSApp.activate(ignoringOtherApps: true)
      }
      Button("Quick Bar (⌘E)") {
        quickBarController.toggle()
      }
      Button(voicePillController.isShown ? "Hide Voice Pill" : "Show Voice Pill") {
        voicePillController.toggle()
      }

      Divider()

      Text(appState.activeTurnID == nil ? "Status: Idle" : "Status: Working")
      if !appState.pendingApprovals.isEmpty {
        Text("Needs Approval: \(appState.pendingApprovals.count)")
      }

      Divider()

      // Menu Bar Update Handling & Installing
      Button("Check for Updates…") {
        Task {
          await appState.updateManager.checkForUpdates(userInitiated: true)
          if appState.updateManager.state.pendingRelease != nil {
            NSApp.activate(ignoringOtherApps: true)
            appState.openUpdateSettings()
          }
        }
      }

      if let pending = appState.updateManager.state.pendingRelease {
        Button(
          appState.updateManager.state.isReadyToInstall
            ? "Install & Relaunch \(pending.version.description)"
            : "Download Update \(pending.version.description)"
        ) {
          Task {
            await appState.updateManager.installAndRelaunch(
              activeTaskCount: appState.workspace.activeTurnIDs.count
            )
          }
        }
      }

      Button("Update Settings…") {
        NSApp.activate(ignoringOtherApps: true)
        appState.openUpdateSettings()
      }

      Divider()

      Button("Quit Brok Bot") {
        NSApp.terminate(nil)
      }
      .keyboardShortcut("q", modifiers: .command)
    } label: {
      Label(
        "Brok",
        systemImage: menuBarSymbolName
      )
    }
  }

  private var menuBarSymbolName: String {
    if !appState.pendingApprovals.isEmpty {
      return "exclamationmark.shield.fill"
    }
    if appState.updateManager.state.pendingRelease != nil {
      return "arrow.down.circle.fill"
    }
    return appState.activeTurnID == nil ? "sparkles" : "bolt.circle.fill"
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
