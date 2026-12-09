import Foundation

public enum UsagePurpose: String, Codable, Sendable, Equatable {
  case primaryTurn = "primary_turn"
  case subagent
  case swarm
  case memoryCurator = "memory_curator"
  case evidenceSelector = "evidence_selector"
  case compaction
  case proactivity
}

public struct UsageRecord: Codable, Equatable, Sendable {
  public var requestID: String
  public var ownerScope: String
  public var agentID: String
  public var threadID: String?
  public var turnID: String?
  public var runID: String
  public var parentRunID: String?
  public var purpose: UsagePurpose
  public var provider: String
  public var model: String
  public var inputTokens: Int
  public var outputTokens: Int
  public var cachedTokens: Int
  public var costUSD: Double
  public var recordedAtMs: Int64

  public init(
    requestID: String,
    ownerScope: String = "person",
    agentID: String,
    threadID: String? = nil,
    turnID: String? = nil,
    runID: String,
    parentRunID: String? = nil,
    purpose: UsagePurpose,
    provider: String,
    model: String,
    inputTokens: Int,
    outputTokens: Int,
    cachedTokens: Int = 0,
    costUSD: Double,
    recordedAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)
  ) {
    self.requestID = requestID
    self.ownerScope = ownerScope
    self.agentID = agentID
    self.threadID = threadID
    self.turnID = turnID
    self.runID = runID
    self.parentRunID = parentRunID
    self.purpose = purpose
    self.provider = provider
    self.model = model
    self.inputTokens = max(0, inputTokens)
    self.outputTokens = max(0, outputTokens)
    self.cachedTokens = max(0, cachedTokens)
    self.costUSD = max(0, costUSD)
    self.recordedAtMs = recordedAtMs
  }
}

public struct UsageTotals: Equatable, Sendable {
  public var calls: Int
  public var inputTokens: Int
  public var outputTokens: Int
  public var cachedTokens: Int
  public var costUSD: Double

  public init(
    calls: Int = 0,
    inputTokens: Int = 0,
    outputTokens: Int = 0,
    cachedTokens: Int = 0,
    costUSD: Double = 0
  ) {
    self.calls = calls
    self.inputTokens = inputTokens
    self.outputTokens = outputTokens
    self.cachedTokens = cachedTokens
    self.costUSD = costUSD
  }
}

/// Idempotent SQLite cost ledger (`usage.sqlite`).
/// Each API request is stored once keyed by `request_id`. Child/subagent runs
/// carry `parent_run_id` and record their own costs without double-counting.
public actor UsageLedgerStore {
  private let db: SQLiteDatabase

  public init(databaseURL: URL) throws {
    self.db = try SQLiteDatabase(url: databaseURL)
    try Self.createSchema(in: db)
  }

  public init(inMemory: Bool = true) throws {
    self.db = try SQLiteDatabase(path: inMemory ? ":memory:" : BrokPaths.defaultPaths.usageDatabaseURL.path)
    try Self.createSchema(in: db)
  }

  private static func createSchema(in db: SQLiteDatabase) throws {
    try db.executeScript("""
      CREATE TABLE IF NOT EXISTS model_usage (
        request_id TEXT PRIMARY KEY,
        owner_scope TEXT NOT NULL,
        agent_id TEXT NOT NULL,
        thread_id TEXT,
        turn_id TEXT,
        run_id TEXT NOT NULL,
        parent_run_id TEXT,
        purpose TEXT NOT NULL,
        provider TEXT NOT NULL,
        model TEXT NOT NULL,
        input_tokens INTEGER NOT NULL,
        output_tokens INTEGER NOT NULL,
        cached_tokens INTEGER NOT NULL,
        cost_usd REAL NOT NULL,
        recorded_at_ms INTEGER NOT NULL
      );
      CREATE INDEX IF NOT EXISTS idx_model_usage_agent_time ON model_usage(agent_id, recorded_at_ms);
      CREATE INDEX IF NOT EXISTS idx_model_usage_thread ON model_usage(thread_id, recorded_at_ms);
      CREATE INDEX IF NOT EXISTS idx_model_usage_run ON model_usage(run_id, parent_run_id);
      """)
  }

  /// Inserts a usage row idempotently. Returns `true` if inserted, `false` if `request_id` already existed.
  @discardableResult
  public func record(_ entry: UsageRecord) throws -> Bool {
    try db.execute("""
      INSERT OR IGNORE INTO model_usage (
        request_id, owner_scope, agent_id, thread_id, turn_id,
        run_id, parent_run_id, purpose, provider, model,
        input_tokens, output_tokens, cached_tokens, cost_usd, recorded_at_ms
      ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
      """,
      bindings: [
        .text(entry.requestID),
        .text(entry.ownerScope),
        .text(entry.agentID),
        entry.threadID.map(SQLiteValue.text) ?? .null,
        entry.turnID.map(SQLiteValue.text) ?? .null,
        .text(entry.runID),
        entry.parentRunID.map(SQLiteValue.text) ?? .null,
        .text(entry.purpose.rawValue),
        .text(entry.provider),
        .text(entry.model),
        .integer(Int64(entry.inputTokens)),
        .integer(Int64(entry.outputTokens)),
        .integer(Int64(entry.cachedTokens)),
        .real(entry.costUSD),
        .integer(entry.recordedAtMs),
      ]
    )
    return db.changes() == 1
  }

  /// Detaches `turn_id` when a thread is cleared/reset while preserving cost history.
  public func detachThread(_ threadID: String) throws {
    try db.execute(
      "UPDATE model_usage SET turn_id = NULL WHERE thread_id = ?;",
      bindings: [.text(threadID)]
    )
  }

  public func totals(
    sinceMs: Int64? = nil,
    agentID: String? = nil,
    threadID: String? = nil
  ) throws -> UsageTotals {
    var clauses: [String] = []
    var bindings: [SQLiteValue] = []
    if let sinceMs {
      clauses.append("recorded_at_ms >= ?")
      bindings.append(.integer(sinceMs))
    }
    if let agentID {
      clauses.append("agent_id = ?")
      bindings.append(.text(agentID))
    }
    if let threadID {
      clauses.append("thread_id = ?")
      bindings.append(.text(threadID))
    }
    let whereSQL = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
    let rows = try db.query("""
      SELECT
        COUNT(*) AS calls,
        COALESCE(SUM(input_tokens), 0) AS input_tokens,
        COALESCE(SUM(output_tokens), 0) AS output_tokens,
        COALESCE(SUM(cached_tokens), 0) AS cached_tokens,
        COALESCE(SUM(cost_usd), 0.0) AS cost_usd
      FROM model_usage
      \(whereSQL);
      """, bindings: bindings)

    guard let row = rows.first else { return UsageTotals() }
    return UsageTotals(
      calls: Int(row["calls"]?.intValue ?? 0),
      inputTokens: Int(row["input_tokens"]?.intValue ?? 0),
      outputTokens: Int(row["output_tokens"]?.intValue ?? 0),
      cachedTokens: Int(row["cached_tokens"]?.intValue ?? 0),
      costUSD: row["cost_usd"]?.doubleValue ?? 0
    )
  }

  public func recordCount() throws -> Int {
    let rows = try db.query("SELECT COUNT(*) AS c FROM model_usage;")
    return Int(rows.first?["c"]?.intValue ?? 0)
  }

  public static func estimateCostUSD(
    inputTokens: Int,
    outputTokens: Int,
    cachedTokens: Int = 0,
    cacheWriteTokens: Int = 0,
    pricing: ModelPricing
  ) -> Double {
    let uncachedInput = max(0, inputTokens - cachedTokens)
    let activeTier = pricing.tiers
      .filter { inputTokens > $0.inputTokensAbove }
      .max { $0.inputTokensAbove < $1.inputTokensAbove }

    let inputRate = activeTier?.inputPerMillion ?? pricing.inputPerMillion
    let outputRate = activeTier?.outputPerMillion ?? pricing.outputPerMillion
    let cacheReadRate = activeTier?.cacheReadPerMillion ?? pricing.cacheReadPerMillion ?? inputRate
    let cacheWriteRate = activeTier?.cacheWritePerMillion ?? pricing.cacheWritePerMillion ?? inputRate

    let total =
      (Double(uncachedInput) * inputRate +
       Double(outputTokens) * outputRate +
       Double(max(0, cachedTokens)) * cacheReadRate +
       Double(max(0, cacheWriteTokens)) * cacheWriteRate) / 1_000_000.0
    return max(0, total)
  }
}
