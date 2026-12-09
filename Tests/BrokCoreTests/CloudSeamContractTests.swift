import Foundation
import Testing
@testable import BrokCore

private actor MockRemoteCloudRuntime: RuntimeBackendPort {
  nonisolated let kind: RuntimeLocationKind = .remoteCloud(URL(string: "https://cloud.brokbot.example")!)
  private var continuations: [UUID: AsyncThrowingStream<RuntimeWireEvent, Error>.Continuation] = [:]

  nonisolated func events(for filter: EventSubscription) -> AsyncThrowingStream<RuntimeWireEvent, Error> {
    AsyncThrowingStream { cont in
      let id = UUID()
      Task { await self.register(id: id, cont: cont) }
      cont.onTermination = { [weak self] _ in
        Task { await self?.unregister(id: id) }
      }
    }
  }

  private func register(id: UUID, cont: AsyncThrowingStream<RuntimeWireEvent, Error>.Continuation) {
    continuations[id] = cont
  }

  private func unregister(id: UUID) {
    continuations.removeValue(forKey: id)
  }

  func submitTurn(_ submission: TurnSubmission) async throws -> TurnReceipt {
    let receipt = TurnReceipt(
      turnID: submission.turnID,
      threadID: submission.threadID,
      sessionID: submission.sessionID,
      fenceToken: 1,
      acceptedAtMs: 1000
    )
    for cont in continuations.values {
      cont.yield(.turnStarted(turnID: submission.turnID, threadID: submission.threadID, agentID: submission.agentID, fenceToken: 1))
      cont.yield(.textDelta(turnID: submission.turnID, threadID: submission.threadID, delta: "Cloud reply"))
      cont.yield(.turnCompleted(turnID: submission.turnID, threadID: submission.threadID, stopReason: "end_turn"))
    }
    return receipt
  }

  func steerTurn(turnID: String, text: String) async throws -> SteerOutcome { .accepted }
  func stopTurn(turnID: String) async throws {}
  func resolveApproval(approvalID: String, decision: ApprovalDecision) async throws {}
  func listAgentsAndTeams() async throws -> AgentWorkspaceSnapshot {
    AgentWorkspaceSnapshot(agents: [.brokMain], teams: [], schedules: [], activeTurnIDs: [])
  }
  func mutateSchedule(_ mutation: ScheduleMutation) async throws {}
}

private struct MockRemoteCDPBrowserProvider: BrowserProviderPort {
  let id = "remote-cdp-browserbase"
  let supportsInteractiveTakeover = true

  func openSession(scope: BrowserSessionScope) async throws -> BrowserSessionHandle {
    BrowserSessionHandle(
      sessionID: scope.sessionID,
      providerID: id,
      takeoverURL: URL(string: "https://live.cloudbrowser.example/session/\(scope.sessionID)")!
    )
  }

  func execute(action: BrowserToolAction, in session: BrowserSessionHandle) async throws -> UntrustedToolOutput {
    UntrustedToolOutput(source: "remote-cdp", content: "Executed \(action) in \(session.sessionID)")
  }

  func closeSession(_ session: BrowserSessionHandle) async throws {}
}

@Suite("Cloud 24/7 Seam Contract Tests")
struct CloudSeamContractTests {
  private func verifyRuntimePort(_ runtime: any RuntimeBackendPort) async throws {
    let snapshot = try await runtime.listAgentsAndTeams()
    #expect(snapshot.agents.contains { $0.id == "brok-main" })

    let stream = runtime.events(for: EventSubscription(threadID: "seam-thread"))
    let collector = Task {
      var collected: [RuntimeWireEvent] = []
      for try await event in stream {
        collected.append(event)
        if case .turnCompleted = event { break }
      }
      return collected
    }

    try await Task.sleep(for: .milliseconds(20))
    let receipt = try await runtime.submitTurn(TurnSubmission(
      turnID: "seam-turn-1",
      threadID: "seam-thread",
      prompt: "Ping"
    ))
    #expect(receipt.turnID == "seam-turn-1")

    let events = try await collector.value
    #expect(events.contains { if case .turnCompleted(let tid, _, _) = $0 { return tid == "seam-turn-1" }; return false })
  }

  @Test("LocalSwiftRuntime and MockRemoteCloudRuntime satisfy Seam 1 contract identically")
  func runtimeSeamContract() async throws {
    let turnStore = try TurnFenceStore(inMemory: true)
    let local = LocalSwiftRuntime(turnStore: turnStore) { ctx in
      await ctx.emit(.textDelta(turnID: ctx.submission.turnID, threadID: ctx.submission.threadID, delta: "Local reply"))
      return TurnExecutionResult(finalText: "Local reply")
    }
    try await verifyRuntimePort(local)

    let cloud = MockRemoteCloudRuntime()
    try await verifyRuntimePort(cloud)
  }

  @Test("RemoteCDPBrowserProvider satisfies Seam 2A contract with live takeover URL")
  func browserSeamContract() async throws {
    let provider: any BrowserProviderPort = MockRemoteCDPBrowserProvider()
    #expect(provider.supportsInteractiveTakeover)

    let handle = try await provider.openSession(scope: BrowserSessionScope(sessionID: "s-cloud", agentID: "brok-main"))
    #expect(handle.takeoverURL != nil)

    let output = try await provider.execute(action: .navigate(url: "https://example.com"), in: handle)
    #expect(output.isExternalUntrusted)
    #expect(output.content.contains("s-cloud"))
    try await provider.closeSession(handle)
  }
}
