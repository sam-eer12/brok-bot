import Foundation
import Testing
@testable import BrokCore

@Suite("Turn Fence and WorkLedger Invariants")
struct TurnFenceAndWorkLedgerTests {
  @Test("Sequential session lock blocks concurrent foreground turns while allowing background sessions")
  func sequentialSessionLock() async throws {
    let store = try TurnFenceStore(inMemory: true)
    let lease1 = try await store.acquireTurnLease(
      turnID: "turn-1",
      threadID: "thread-main",
      agentID: "brok-main",
      prompt: "First turn"
    )
    #expect(lease1.fenceToken == 1)

    await #expect(throws: TurnFenceError.sessionBusy(sessionID: "thread-main")) {
      try await store.acquireTurnLease(
        turnID: "turn-2",
        threadID: "thread-main",
        agentID: "brok-main",
        prompt: "Concurrent turn on same session"
      )
    }

    // Background task session gets its own session_id == turnID and runs concurrently
    let bgLease = try await store.acquireTurnLease(
      turnID: "bg-turn-1",
      threadID: "thread-main",
      agentID: "brok-main",
      prompt: "Background job",
      background: true,
      parentTurnID: "turn-1"
    )
    #expect(bgLease.sessionID == "bg-turn-1")
    #expect(bgLease.fenceToken == 2)
  }

  @Test("Stop revokes fence_token and refuses late withTurnLock writes")
  func stopRevokesFenceToken() async throws {
    let store = try TurnFenceStore(inMemory: true)
    let lease = try await store.acquireTurnLease(
      turnID: "turn-stop",
      threadID: "thread-1",
      agentID: "brok-main",
      prompt: "Do work"
    )

    let wroteBeforeStop = try await store.withTurnLock(turnID: lease.turnID, fenceToken: lease.fenceToken) {
      "committed"
    }
    #expect(wroteBeforeStop == "committed")

    let revokedToken = try await store.revokeTurn(turnID: lease.turnID, reason: "User pressed Stop")
    #expect(revokedToken == lease.fenceToken + 1)

    await #expect(throws: TurnFenceError.staleFence(turnID: lease.turnID, expected: lease.fenceToken)) {
      try await store.withTurnLock(turnID: lease.turnID, fenceToken: lease.fenceToken) {
        "late write must fail"
      }
    }

    await #expect(throws: TurnFenceError.staleFence(turnID: lease.turnID, expected: lease.fenceToken)) {
      try await store.appendMessage(
        threadID: "thread-1",
        turnID: lease.turnID,
        fenceToken: lease.fenceToken,
        role: .assistant,
        content: "Late output after Stop"
      )
    }
  }

  @Test("WorkLedger enforces transition state machine, deduplication, and crash recovery")
  func workLedgerStateMachine() async throws {
    let ledger = try WorkLedger(inMemory: true)

    let first = try await ledger.enqueue(
      kind: .schedule,
      owner: "brok-main",
      dedupeKey: "sched-1:1000",
      payload: "Morning brief",
      dueAtMs: 1000
    )
    #expect(first.isNew)
    #expect(first.row.state == .queued)

    // Duplicate key returns existing row without creating a second row
    let duplicate = try await ledger.enqueue(
      kind: .schedule,
      owner: "brok-main",
      dedupeKey: "sched-1:1000",
      payload: "Morning brief duplicate",
      dueAtMs: 1000
    )
    #expect(!duplicate.isNew)
    #expect(duplicate.row.id == first.row.id)

    let started = try await ledger.transition(id: first.row.id, from: .queued, to: .started)
    #expect(started)

    // SQLite trigger rejects illegal state regressions (started -> queued)
    await #expect(throws: SQLiteError.self) {
      try await ledger.forceStateForTesting(id: first.row.id, to: .queued)
    }

    // Crash recovery marks started rows as missed so uncertain runs never auto-retry
    let recovered = try await ledger.recoverAfterLaunch(nowMs: 2000)
    #expect(recovered == 1)

    let missedRows = try await ledger.rows(state: .missed)
    #expect(missedRows.count == 1)
    #expect(missedRows[0].id == first.row.id)

    // SQLite trigger rejects leaving a final state (missed -> started)
    await #expect(throws: SQLiteError.self) {
      try await ledger.forceStateForTesting(id: first.row.id, to: .started)
    }
  }
}
