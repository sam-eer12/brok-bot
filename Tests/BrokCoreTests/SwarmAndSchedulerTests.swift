import Foundation
import Testing
@testable import BrokCore

private struct MockProactivitySource: ProactivitySource {
  let id = "mock-mail"
  let items: [ProactiveObservation]

  func pollNewObservations() async throws -> [ProactiveObservation] {
    items
  }
}

@Suite("Swarm Board, AgentRegistry, Scheduler, and Proactivity")
struct SwarmAndSchedulerTests {
  @Test("AgentRegistry seeds Brok and SwarmBoard coordinates 3 concurrent agents sharing team memory")
  func concurrentSwarmAndSharedTeamMemory() async throws {
    let registry = AgentRegistry(seedPrimaryBrok: true)
    let primary = await registry.agent(id: "brok-main")
    #expect(primary?.isPrimary == true)
    #expect(primary?.name == "Brok")

    let board = SwarmBoard(maxConcurrency: 3)
    let mem = try MemoryStore(inMemory: true)

    try await withThrowingTaskGroup(of: Void.self) { group in
      for idx in 1...3 {
        let agentID = "worker-\(idx)"
        let turnID = "swarm-turn-\(idx)"
        group.addTask {
          try await board.acquireSlot(turnID: turnID, agentID: agentID)
          _ = try await mem.upsert(MemoryEntry(
            scopeKind: .team,
            scopeID: "alpha-team",
            area: .lessons,
            slug: "finding-\(idx)",
            body: "Shared insight \(idx) from \(agentID)"
          ))
          await board.post(SwarmMessage(
            teamID: "alpha-team",
            fromAgentID: agentID,
            body: "Completed slice \(idx) — handing off to @brok-main and @qa-agent"
          ))
          await board.releaseSlot(turnID: turnID)
        }
      }
      try await group.waitForAll()
    }

    #expect(await board.activeSlotCount() == 0)
    let messages = await board.messages(teamID: "alpha-team", mentioning: "brok-main")
    #expect(messages.count == 3)
    let teamIndex = try await mem.l0Index(teamID: "alpha-team")
    #expect(teamIndex.contains("finding-1"))
    #expect(teamIndex.contains("finding-2"))
    #expect(teamIndex.contains("finding-3"))

    // 4th concurrent slot throws when 3 are active
    try await board.acquireSlot(turnID: "t1", agentID: "a1")
    try await board.acquireSlot(turnID: "t2", agentID: "a2")
    try await board.acquireSlot(turnID: "t3", agentID: "a3")
    await #expect(throws: SwarmConcurrencyError.maxConcurrencyReached(limit: 3)) {
      try await board.acquireSlot(turnID: "t4", agentID: "a4")
    }
  }

  @Test("CronExpression computes step intervals, weekday schedules, and month rollovers")
  func cronExpressionNextDates() throws {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(secondsFromGMT: 0)!

    let stepCron = try CronExpression("*/15 * * * *")
    let base = cal.date(from: DateComponents(year: 2026, month: 3, day: 31, hour: 23, minute: 50))!
    let nextRollover = stepCron.nextDate(after: base, calendar: cal)!
    let comps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: nextRollover)
    #expect(comps.year == 2026)
    #expect(comps.month == 4)
    #expect(comps.day == 1)
    #expect(comps.hour == 0)
    #expect(comps.minute == 0)

    // Friday 2026-04-03 10:00 -> next weekday 09:00 is Monday 2026-04-06
    let weekdayCron = try CronExpression("0 9 * * 1-5")
    let friday = cal.date(from: DateComponents(year: 2026, month: 4, day: 3, hour: 10, minute: 0))!
    let nextMonday = weekdayCron.nextDate(after: friday, calendar: cal)!
    let monComps = cal.dateComponents([.month, .day, .hour, .minute], from: nextMonday)
    #expect(monComps.month == 4)
    #expect(monComps.day == 6)
    #expect(monComps.hour == 9)
    #expect(monComps.minute == 0)
  }

  @Test("BrokScheduler detects missed-while-asleep runs, trips circuit breaker, and ProactivityObserver drafts proposals")
  func schedulerAndProactivity() async throws {
    let workLedger = try WorkLedger(inMemory: true)
    let scheduler = BrokScheduler(graceWindowMs: 60_000)

    let pastDueMs = Int64(Date().timeIntervalSince1970 * 1000) - 300_000
    try await scheduler.upsert(ScheduleDefinition(
      id: "morning-brief",
      name: "Morning Brief",
      cronExpression: "0 9 * * *",
      prompt: "Summarize calendar",
      maxConsecutiveFailures: 2,
      nextDueAtMs: pastDueMs
    ))

    let missed = try await scheduler.detectMissedRuns(workLedger: workLedger)
    #expect(missed.count == 1)
    #expect(missed[0].scheduleID == "morning-brief")

    // Circuit breaker pauses after 2 consecutive failures
    await scheduler.recordRunOutcome(scheduleID: "morning-brief", succeeded: false)
    #expect(await scheduler.schedule(id: "morning-brief")?.enabled == true)
    await scheduler.recordRunOutcome(scheduleID: "morning-brief", succeeded: false)
    let tripped = await scheduler.schedule(id: "morning-brief")
    #expect(tripped?.enabled == false)
    #expect(tripped?.needsAttention == true)

    // ProactivityObserver creates Trust-gated proposals in WorkLedger and dedupes repeats
    let observer = ProactivityObserver()
    await observer.registerSource(MockProactivitySource(items: [
      ProactiveObservation(
        sourceID: "mock-mail",
        itemID: "email-42",
        summary: "Flight delay notice",
        suggestedPrompt: "Draft reschedule message"
      ),
    ]))

    let created1 = try await observer.pollOnce(workLedger: workLedger)
    let created2 = try await observer.pollOnce(workLedger: workLedger)
    #expect(created1.count == 1)
    #expect(created1[0].kind == .proposal)
    #expect(created1[0].state == .queued)
    #expect(created2.isEmpty)
  }
}
