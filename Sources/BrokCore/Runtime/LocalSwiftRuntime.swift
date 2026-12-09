import Foundation

public struct TurnExecutionContext: Sendable {
  public var submission: TurnSubmission
  public var lease: TurnLease
  public var agent: AgentProfile
  public var emit: @Sendable (RuntimeWireEvent) async -> Void
  public var dequeueSteer: @Sendable () async -> String?

  public init(
    submission: TurnSubmission,
    lease: TurnLease,
    agent: AgentProfile,
    emit: @escaping @Sendable (RuntimeWireEvent) async -> Void,
    dequeueSteer: @escaping @Sendable () async -> String?
  ) {
    self.submission = submission
    self.lease = lease
    self.agent = agent
    self.emit = emit
    self.dequeueSteer = dequeueSteer
  }
}

public struct TurnExecutionResult: Sendable, Equatable {
  public var finalText: String
  public var stopReason: String
  public var unusedSteers: [String]

  public init(finalText: String, stopReason: String = "end_turn", unusedSteers: [String] = []) {
    self.finalText = finalText
    self.stopReason = stopReason
    self.unusedSteers = unusedSteers
  }
}

public typealias TurnExecutor = @Sendable (TurnExecutionContext) async throws -> TurnExecutionResult

/// In-process macOS implementation of Seam 1 (`RuntimeBackendPort`).
/// Coordinates `TurnFenceStore`, `AgentRegistry`, `SwarmBoard`, `ApprovalGate`, and `BrokScheduler`.
public actor LocalSwiftRuntime: RuntimeBackendPort {
  public nonisolated let kind: RuntimeLocationKind = .localMac

  public let turnStore: TurnFenceStore
  public let agentRegistry: AgentRegistry
  public let swarmBoard: SwarmBoard
  public let approvalGate: ApprovalGate
  public let scheduler: BrokScheduler

  private let executor: TurnExecutor
  private var activeTasks: [String: Task<Void, Never>] = [:]
  private var pendingSteers: [String: [String]] = [:]
  private var subscribers: [UUID: (filter: EventSubscription, continuation: AsyncThrowingStream<RuntimeWireEvent, Error>.Continuation)] = [:]

  public init(
    turnStore: TurnFenceStore,
    agentRegistry: AgentRegistry = AgentRegistry(),
    swarmBoard: SwarmBoard = SwarmBoard(),
    approvalGate: ApprovalGate = ApprovalGate(),
    scheduler: BrokScheduler = BrokScheduler(),
    executor: @escaping TurnExecutor
  ) {
    self.turnStore = turnStore
    self.agentRegistry = agentRegistry
    self.swarmBoard = swarmBoard
    self.approvalGate = approvalGate
    self.scheduler = scheduler
    self.executor = executor
  }

  public nonisolated func events(for filter: EventSubscription) -> AsyncThrowingStream<RuntimeWireEvent, Error> {
    AsyncThrowingStream { continuation in
      let id = UUID()
      Task { await self.addSubscriber(id: id, filter: filter, continuation: continuation) }
      continuation.onTermination = { [weak self] _ in
        Task { await self?.removeSubscriber(id: id) }
      }
    }
  }

  public func submitTurn(_ submission: TurnSubmission) async throws -> TurnReceipt {
    let agent = await agentRegistry.agent(id: submission.agentID) ?? .brokMain
    let nowMs = Int64(Date().timeIntervalSince1970 * 1000)

    let lease = try await turnStore.acquireTurnLease(
      turnID: submission.turnID,
      threadID: submission.threadID,
      sessionID: submission.sessionID,
      agentID: agent.id,
      prompt: submission.prompt,
      background: submission.background,
      parentTurnID: submission.parentTurnID,
      nowMs: nowMs
    )

    do {
      try await swarmBoard.acquireSlot(turnID: lease.turnID, agentID: agent.id)
      _ = try await turnStore.appendMessage(
        threadID: submission.threadID,
        turnID: lease.turnID,
        role: .user,
        content: submission.prompt,
        nowMs: nowMs
      )
    } catch {
      await swarmBoard.releaseSlot(turnID: lease.turnID)
      _ = try? await turnStore.revokeTurn(turnID: lease.turnID, reason: "Failed to start turn")
      throw error
    }

    broadcast(.turnStarted(
      turnID: lease.turnID,
      threadID: lease.threadID,
      agentID: agent.id,
      fenceToken: lease.fenceToken
    ), agentID: agent.id)

    let task = Task { [weak self] in
      guard let self else { return }
      await self.runTurn(submission: submission, lease: lease, agent: agent)
    }
    activeTasks[lease.turnID] = task

    return TurnReceipt(
      turnID: lease.turnID,
      threadID: lease.threadID,
      sessionID: lease.sessionID,
      fenceToken: lease.fenceToken,
      acceptedAtMs: nowMs
    )
  }

  public func steerTurn(turnID: String, text: String) async throws -> SteerOutcome {
    guard activeTasks[turnID] != nil else {
      return .handedBack(text)
    }
    var list = pendingSteers[turnID] ?? []
    list.append(text)
    pendingSteers[turnID] = list
    return .accepted
  }

  public func stopTurn(turnID: String) async throws {
    _ = try await turnStore.revokeTurn(turnID: turnID, reason: "Stopped by user")
    activeTasks[turnID]?.cancel()
    activeTasks.removeValue(forKey: turnID)
    pendingSteers.removeValue(forKey: turnID)
    await approvalGate.cancelAllWaiters(forTurnID: turnID)
    await swarmBoard.releaseSlot(turnID: turnID)
    broadcast(.turnStopped(turnID: turnID, threadID: "", reason: "Stopped by user"), agentID: nil)
  }

  public func resolveApproval(approvalID: String, decision: ApprovalDecision) async throws {
    await approvalGate.resolve(approvalID: approvalID, decision: decision)
    let approved: Bool = if case .approveOnce = decision { true } else { false }
    broadcast(.approvalResolved(approvalID: approvalID, approved: approved), agentID: nil)
  }

  public func listAgentsAndTeams() async throws -> AgentWorkspaceSnapshot {
    let agents = await agentRegistry.allAgents()
    let teams = await agentRegistry.allTeams()
    let schedules = await scheduler.allSchedules()
    let activeTurnIDs = try await turnStore.activeTurnIDs()
    return AgentWorkspaceSnapshot(
      agents: agents,
      teams: teams,
      schedules: schedules,
      activeTurnIDs: activeTurnIDs
    )
  }

  public func mutateSchedule(_ mutation: ScheduleMutation) async throws {
    switch mutation {
    case .upsert(let def):
      try await scheduler.upsert(def)
    case .setEnabled(let id, let enabled):
      await scheduler.setEnabled(id: id, enabled: enabled)
    case .delete(let id):
      await scheduler.delete(id: id)
    }
  }

  private func runTurn(submission: TurnSubmission, lease: TurnLease, agent: AgentProfile) async {
    let context = TurnExecutionContext(
      submission: submission,
      lease: lease,
      agent: agent,
      emit: { [weak self] event in
        await self?.broadcast(event, agentID: agent.id)
      },
      dequeueSteer: { [weak self] in
        await self?.popSteer(turnID: lease.turnID)
      }
    )

    defer {
      activeTasks.removeValue(forKey: lease.turnID)
      pendingSteers.removeValue(forKey: lease.turnID)
      Task { await self.swarmBoard.releaseSlot(turnID: lease.turnID) }
    }

    do {
      let result = try await executor(context)
      guard !Task.isCancelled else { return }

      if !result.finalText.isEmpty {
        _ = try? await turnStore.appendMessage(
          threadID: submission.threadID,
          turnID: lease.turnID,
          fenceToken: lease.fenceToken,
          role: .assistant,
          content: result.finalText
        )
      }
      try? await turnStore.finishTurn(
        turnID: lease.turnID,
        fenceToken: lease.fenceToken,
        status: .completed
      )
      broadcast(.turnCompleted(
        turnID: lease.turnID,
        threadID: submission.threadID,
        stopReason: result.stopReason
      ), agentID: agent.id)
    } catch is CancellationError {
      // StopTurn already handled revocation & broadcast
    } catch {
      try? await turnStore.finishTurn(
        turnID: lease.turnID,
        fenceToken: lease.fenceToken,
        status: .failed,
        error: error.localizedDescription
      )
      broadcast(.turnFailed(
        turnID: lease.turnID,
        threadID: submission.threadID,
        error: error.localizedDescription
      ), agentID: agent.id)
    }
  }

  private func popSteer(turnID: String) -> String? {
    guard var list = pendingSteers[turnID], !list.isEmpty else { return nil }
    let next = list.removeFirst()
    pendingSteers[turnID] = list
    return next
  }

  private func addSubscriber(
    id: UUID,
    filter: EventSubscription,
    continuation: AsyncThrowingStream<RuntimeWireEvent, Error>.Continuation
  ) {
    subscribers[id] = (filter, continuation)
  }

  private func removeSubscriber(id: UUID) {
    subscribers.removeValue(forKey: id)
  }

  private func broadcast(_ event: RuntimeWireEvent, agentID: String?) {
    for sub in subscribers.values {
      if matches(event: event, agentID: agentID, filter: sub.filter) {
        sub.continuation.yield(event)
      }
    }
  }

  private func matches(event: RuntimeWireEvent, agentID: String?, filter: EventSubscription) -> Bool {
    if let filterAgent = filter.agentID, let agentID, filterAgent != agentID {
      return false
    }
    if let filterThread = filter.threadID {
      switch event {
      case .turnStarted(_, let threadID, _, _),
           .textDelta(_, let threadID, _),
           .thinkingDelta(_, let threadID, _),
           .toolStarted(_, let threadID, _, _),
           .toolFinished(_, let threadID, _, _, _),
           .turnCompleted(_, let threadID, _),
           .turnStopped(_, let threadID, _),
           .turnFailed(_, let threadID, _):
        return threadID.isEmpty || threadID == filterThread
      case .swarmPosted:
        return filter.includeSwarmEvents
      case .approvalRequired, .approvalResolved:
        return true
      }
    }
    if case .swarmPosted = event, !filter.includeSwarmEvents {
      return false
    }
    return true
  }
}
