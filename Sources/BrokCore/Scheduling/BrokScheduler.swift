import Foundation

public struct ScheduleDefinition: Codable, Equatable, Identifiable, Sendable {
  public var id: String
  public var name: String
  public var agentID: String
  public var cronExpression: String
  public var prompt: String
  public var enabled: Bool
  public var maxConsecutiveFailures: Int
  public var consecutiveFailures: Int
  public var weeklyTokenBudget: Int?
  public var weeklyTokensUsed: Int
  public var needsAttention: Bool
  public var lastRunAtMs: Int64?
  public var nextDueAtMs: Int64?

  public init(
    id: String = UUID().uuidString,
    name: String,
    agentID: String = AgentProfile.brokMain.id,
    cronExpression: String,
    prompt: String,
    enabled: Bool = true,
    maxConsecutiveFailures: Int = 3,
    consecutiveFailures: Int = 0,
    weeklyTokenBudget: Int? = nil,
    weeklyTokensUsed: Int = 0,
    needsAttention: Bool = false,
    lastRunAtMs: Int64? = nil,
    nextDueAtMs: Int64? = nil
  ) {
    self.id = id
    self.name = name
    self.agentID = agentID
    self.cronExpression = cronExpression
    self.prompt = prompt
    self.enabled = enabled
    self.maxConsecutiveFailures = max(1, maxConsecutiveFailures)
    self.consecutiveFailures = consecutiveFailures
    self.weeklyTokenBudget = weeklyTokenBudget
    self.weeklyTokensUsed = weeklyTokensUsed
    self.needsAttention = needsAttention
    self.lastRunAtMs = lastRunAtMs
    self.nextDueAtMs = nextDueAtMs
  }
}

public struct MissedScheduleNotice: Equatable, Sendable {
  public var scheduleID: String
  public var name: String
  public var dueAtMs: Int64

  public init(scheduleID: String, name: String, dueAtMs: Int64) {
    self.scheduleID = scheduleID
    self.name = name
    self.dueAtMs = dueAtMs
  }
}

/// Manages recurring schedules, sleep-miss detection, failure circuit breakers,
/// and weekly token budget enforcement.
public actor BrokScheduler {
  private var schedules: [String: ScheduleDefinition] = [:]
  private let graceWindowMs: Int64

  public init(graceWindowMs: Int64 = 120_000) {
    self.graceWindowMs = max(1_000, graceWindowMs)
  }

  public func upsert(_ schedule: ScheduleDefinition, now: Date = Date()) throws {
    var updated = schedule
    if updated.nextDueAtMs == nil, updated.enabled {
      let cron = try CronExpression(updated.cronExpression)
      if let next = cron.nextDate(after: now) {
        updated.nextDueAtMs = Int64(next.timeIntervalSince1970 * 1000)
      }
    }
    schedules[updated.id] = updated
  }

  public func setEnabled(id: String, enabled: Bool) {
    guard var item = schedules[id] else { return }
    item.enabled = enabled
    if enabled {
      item.needsAttention = false
      item.consecutiveFailures = 0
    }
    schedules[id] = item
  }

  public func delete(id: String) {
    schedules.removeValue(forKey: id)
  }

  public func allSchedules() -> [ScheduleDefinition] {
    schedules.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
  }

  public func schedule(id: String) -> ScheduleDefinition? {
    schedules[id]
  }

  /// Detects runs missed while the Mac was asleep (past `nextDueAtMs + graceWindowMs`),
  /// advancing `nextDueAtMs` to the next future slot and returning notices for the UI
  /// *"Missed while asleep — Run now?"* card without silently firing stale routines.
  public func detectMissedRuns(
    now: Date = Date(),
    workLedger: WorkLedger? = nil
  ) async throws -> [MissedScheduleNotice] {
    let nowMs = Int64(now.timeIntervalSince1970 * 1000)
    var missed: [MissedScheduleNotice] = []

    for (id, var item) in schedules where item.enabled {
      guard let dueMs = item.nextDueAtMs else { continue }
      if nowMs - dueMs > graceWindowMs {
        missed.append(MissedScheduleNotice(scheduleID: id, name: item.name, dueAtMs: dueMs))

        if let workLedger {
          let enq = try await workLedger.enqueue(
            kind: .schedule,
            owner: item.agentID,
            dedupeKey: "schedule:\(id):\(dueMs)",
            payload: item.prompt,
            dueAtMs: dueMs,
            nowMs: nowMs
          )
          _ = try await workLedger.transition(
            id: enq.row.id,
            from: .queued,
            to: .missed,
            note: "Missed while asleep.",
            nowMs: nowMs
          )
        }

        if let cron = try? CronExpression(item.cronExpression),
           let next = cron.nextDate(after: now)
        {
          item.nextDueAtMs = Int64(next.timeIntervalSince1970 * 1000)
        }
        schedules[id] = item
      }
    }
    return missed
  }

  /// Returns schedules due within the active window `[dueMs, dueMs + graceWindowMs]`.
  public func dueSchedules(now: Date = Date()) -> [ScheduleDefinition] {
    let nowMs = Int64(now.timeIntervalSince1970 * 1000)
    return schedules.values.filter { item in
      guard item.enabled, !item.needsAttention, let dueMs = item.nextDueAtMs else { return false }
      if let cap = item.weeklyTokenBudget, item.weeklyTokensUsed >= cap { return false }
      return nowMs >= dueMs && (nowMs - dueMs) <= graceWindowMs
    }
  }

  /// Updates consecutive failures & weekly token budget. Automatically pauses the schedule
  /// and marks `needsAttention = true` when either the circuit breaker or token budget trips.
  public func recordRunOutcome(
    scheduleID: String,
    succeeded: Bool,
    tokensUsed: Int = 0,
    now: Date = Date()
  ) {
    guard var item = schedules[scheduleID] else { return }
    item.lastRunAtMs = Int64(now.timeIntervalSince1970 * 1000)
    item.weeklyTokensUsed += max(0, tokensUsed)

    if succeeded {
      item.consecutiveFailures = 0
    } else {
      item.consecutiveFailures += 1
      if item.consecutiveFailures >= item.maxConsecutiveFailures {
        item.enabled = false
        item.needsAttention = true
      }
    }

    if let budget = item.weeklyTokenBudget, item.weeklyTokensUsed >= budget {
      item.enabled = false
      item.needsAttention = true
    }

    if item.enabled, let cron = try? CronExpression(item.cronExpression), let next = cron.nextDate(after: now) {
      item.nextDueAtMs = Int64(next.timeIntervalSince1970 * 1000)
    }
    schedules[scheduleID] = item
  }

  public func resetWeeklyTokenUsage() {
    for id in schedules.keys {
      schedules[id]?.weeklyTokensUsed = 0
    }
  }
}
