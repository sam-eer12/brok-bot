import Foundation

public enum CronParseError: Error, LocalizedError, Sendable, Equatable {
  case invalidFieldCount(Int)
  case invalidToken(String)
  case valueOutOfBounds(Int, range: ClosedRange<Int>)

  public var errorDescription: String? {
    switch self {
    case .invalidFieldCount(let count):
      return "Expected 5 cron fields (minute hour day month weekday), got \(count)."
    case .invalidToken(let token):
      return "Invalid cron token: \(token)"
    case .valueOutOfBounds(let val, let range):
      return "Cron value \(val) out of allowed bounds \(range.lowerBound)...\(range.upperBound)."
    }
  }
}

/// Pure-Swift 5-field cron expression parser (`minute hour dayOfMonth month dayOfWeek`).
/// Supports `*`, `*/step`, `a-b`, `a-b/step`, and comma-separated lists.
public struct CronExpression: Equatable, Sendable {
  public let raw: String
  public let minutes: Set<Int>
  public let hours: Set<Int>
  public let daysOfMonth: Set<Int>
  public let months: Set<Int>
  public let daysOfWeek: Set<Int> // 0...6 (0 = Sunday)

  public init(_ expression: String) throws {
    self.raw = expression
    let fields = expression.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    guard fields.count == 5 else {
      throw CronParseError.invalidFieldCount(fields.count)
    }

    self.minutes = try Self.parseField(fields[0], range: 0...59)
    self.hours = try Self.parseField(fields[1], range: 0...23)
    self.daysOfMonth = try Self.parseField(fields[2], range: 1...31)
    self.months = try Self.parseField(fields[3], range: 1...12)
    let rawDOW = try Self.parseField(fields[4], range: 0...7)
    // Normalize 7 -> 0 for Sunday
    self.daysOfWeek = Set(rawDOW.map { $0 == 7 ? 0 : $0 })
  }

  /// Computes the next fire date strictly after `date` (within a 4-year search window).
  public func nextDate(after date: Date, calendar: Calendar = .autoupdatingCurrent) -> Date? {
    var comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
    comps.second = 0
    comps.nanosecond = 0
    guard let rounded = calendar.date(from: comps),
          var candidate = calendar.date(byAdding: .minute, value: 1, to: rounded)
    else {
      return nil
    }

    let maxIterations = 4 * 366 * 24 * 60
    for _ in 0..<maxIterations {
      let c = calendar.dateComponents([.month, .day, .weekday, .hour, .minute], from: candidate)
      guard let month = c.month,
            let day = c.day,
            let weekday = c.weekday,
            let hour = c.hour,
            let minute = c.minute
      else {
        return nil
      }
      // Calendar weekday: 1 = Sunday ... 7 = Saturday -> 0...6
      let dow = weekday - 1

      if !months.contains(month) {
        if let nextMonth = calendar.date(byAdding: .month, value: 1, to: startOfMonth(for: candidate, calendar: calendar)) {
          candidate = nextMonth
          continue
        }
      }
      if !daysOfMonth.contains(day) || !daysOfWeek.contains(dow) {
        if let nextDay = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: candidate)) {
          candidate = nextDay
          continue
        }
      }
      if !hours.contains(hour) {
        if let nextHour = calendar.date(byAdding: .hour, value: 1, to: startOfHour(for: candidate, calendar: calendar)) {
          candidate = nextHour
          continue
        }
      }
      if minutes.contains(minute) {
        return candidate
      }
      guard let nextMin = calendar.date(byAdding: .minute, value: 1, to: candidate) else {
        return nil
      }
      candidate = nextMin
    }
    return nil
  }

  private func startOfMonth(for date: Date, calendar: Calendar) -> Date {
    var comps = calendar.dateComponents([.year, .month], from: date)
    comps.day = 1
    comps.hour = 0
    comps.minute = 0
    return calendar.date(from: comps) ?? date
  }

  private func startOfHour(for date: Date, calendar: Calendar) -> Date {
    var comps = calendar.dateComponents([.year, .month, .day, .hour], from: date)
    comps.minute = 0
    return calendar.date(from: comps) ?? date
  }

  private static func parseField(_ token: String, range: ClosedRange<Int>) throws -> Set<Int> {
    var result: Set<Int> = []
    for part in token.split(separator: ",").map(String.init) {
      let stepParts = part.split(separator: "/", maxSplits: 1).map(String.init)
      let base = stepParts[0]
      let step: Int
      if stepParts.count == 2 {
        guard let parsedStep = Int(stepParts[1]), parsedStep > 0 else {
          throw CronParseError.invalidToken(part)
        }
        step = parsedStep
      } else {
        step = 1
      }

      let bounds: ClosedRange<Int>
      if base == "*" {
        bounds = range
      } else if base.contains("-") {
        let rangeParts = base.split(separator: "-", maxSplits: 1).map(String.init)
        guard rangeParts.count == 2,
              let start = Int(rangeParts[0]),
              let end = Int(rangeParts[1]),
              start <= end
        else {
          throw CronParseError.invalidToken(part)
        }
        guard range.contains(start) else { throw CronParseError.valueOutOfBounds(start, range: range) }
        guard range.contains(end) else { throw CronParseError.valueOutOfBounds(end, range: range) }
        bounds = start...end
      } else {
        guard let single = Int(base) else {
          throw CronParseError.invalidToken(part)
        }
        guard range.contains(single) else { throw CronParseError.valueOutOfBounds(single, range: range) }
        bounds = stepParts.count == 2 ? (single...range.upperBound) : (single...single)
      }

      var val = bounds.lowerBound
      while val <= bounds.upperBound {
        result.insert(val)
        val += step
      }
    }
    return result
  }
}
