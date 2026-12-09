import Foundation
import Testing
@testable import BrokCore

@Suite("ProviderTable, ModelEffort, and UsageLedger")
struct UsageLedgerAndModelsTests {
  @Test("ProviderTable exposes 40+ BYOK providers and validates URL field interpolation safely")
  func providerTableAndSafeValues() {
    #expect(ProviderTable.entries.count >= 40)
    #expect(ProviderTable.entry(id: "anthropic")?.wire == .anthropicMessages)
    #expect(ProviderTable.entry(id: "openai")?.wire == .openaiChat)
    #expect(ProviderTable.entry(id: "xai") != nil)
    #expect(ProviderTable.entry(id: "ollama")?.keyless == true)

    let azure = ProviderTable.entry(id: "azure")!
    #expect(azure.address([.resource: "my-corp-ai"]) == "https://my-corp-ai.openai.azure.com/openai/v1")

    // Reject path/query/userinfo injection attempts
    #expect(!ProviderEntry.safeValue("../evil"))
    #expect(!ProviderEntry.safeValue("host.com/path"))
    #expect(!ProviderEntry.safeValue("user@evil.com"))
    #expect(!ProviderEntry.safeValue("foo?bar=1"))
    #expect(azure.address([.resource: "evil.com/path?"]) == nil)
  }

  @Test("ModelEffort clamping and model routing precedence match Nod semantics")
  func effortClampingAndRouting() {
    #expect(ModelEffort.lightestEffort(in: [.high, .medium, .low]) == .low)
    #expect(ModelEffort.checkEffort(in: [.low, .medium, .high]) == .medium)
    #expect(ModelEffort.lighterEffort(in: [.minimal, .medium, .high], current: .high) == .medium)
    #expect(ModelEffort.clamp(.xhigh, supported: [.off, .low, .medium]) == .medium)
    #expect(ModelEffort.clamp(.minimal, supported: [.medium, .high]) == .medium)

    let primary = ModelSelection(connectionID: "conn-anthropic", modelID: "claude-sonnet-4", effort: .high)
    let helper = ModelSelection(connectionID: "conn-groq", modelID: "llama-3.1-8b", effort: .off)
    let taskOverride = ModelSelection(connectionID: "conn-openai", modelID: "gpt-4o", effort: .medium)

    let config = ModelRoutingConfig(
      activeConnectionIDs: ["conn-anthropic", "conn-groq", "conn-openai"],
      primarySelection: primary,
      helperSelection: helper,
      backupSelections: [helper, taskOverride],
      scheduleRoute: .helper,
      backgroundRoute: .helper
    )

    #expect(config.routeModel(kind: .chat)?.follows == .chat)
    #expect(config.routeModel(kind: .chat, taskOverride: taskOverride)?.follows == .task)
    #expect(config.routeModel(kind: .schedule)?.follows == .helper)
    #expect(config.routeModel(kind: .schedule)?.selection == helper)
    #expect(config.backups(excluding: primary) == [helper, taskOverride])
  }

  @Test("UsageLedger deduplicates request_id, computes tiered USD, and survives thread reset")
  func usageLedgerIdempotencyAndCost() async throws {
    let ledger = try UsageLedgerStore(inMemory: true)

    let pricing = ModelPricing(
      inputPerMillion: 3.0,
      outputPerMillion: 15.0,
      cacheReadPerMillion: 0.30,
      cacheWritePerMillion: 3.75,
      tiers: [
        ModelPricingTier(inputTokensAbove: 200_000, inputPerMillion: 6.0, outputPerMillion: 22.5, cacheReadPerMillion: 0.60),
      ]
    )

    let normalCost = UsageLedgerStore.estimateCostUSD(
      inputTokens: 100_000,
      outputTokens: 10_000,
      cachedTokens: 50_000,
      pricing: pricing
    )
    // uncached = 50k * 3/M = 0.15; cached = 50k * 0.3/M = 0.015; output = 10k * 15/M = 0.15 => 0.315
    #expect(abs(normalCost - 0.315) < 0.0001)

    let tieredCost = UsageLedgerStore.estimateCostUSD(
      inputTokens: 300_000,
      outputTokens: 1_000,
      cachedTokens: 0,
      pricing: pricing
    )
    // 300k * 6.0/M + 1k * 22.5/M = 1.8 + 0.0225 = 1.8225
    #expect(abs(tieredCost - 1.8225) < 0.0001)

    let parentRow = UsageRecord(
      requestID: "req-1",
      agentID: "brok-main",
      threadID: "thread-1",
      turnID: "turn-1",
      runID: "run-parent",
      purpose: .primaryTurn,
      provider: "anthropic",
      model: "claude-sonnet-4",
      inputTokens: 1000,
      outputTokens: 200,
      cachedTokens: 400,
      costUSD: 0.01
    )
    let inserted1 = try await ledger.record(parentRow)
    let insertedDup = try await ledger.record(parentRow)
    #expect(inserted1)
    #expect(!insertedDup)

    let childRow = UsageRecord(
      requestID: "req-2",
      agentID: "brok-main",
      threadID: "thread-1",
      turnID: "turn-1",
      runID: "run-child",
      parentRunID: "run-parent",
      purpose: .subagent,
      provider: "anthropic",
      model: "claude-haiku",
      inputTokens: 500,
      outputTokens: 100,
      costUSD: 0.002
    )
    #expect(try await ledger.record(childRow))

    try await ledger.detachThread("thread-1")
    let totals = try await ledger.totals(threadID: "thread-1")
    #expect(totals.calls == 2)
    #expect(totals.inputTokens == 1500)
    #expect(totals.outputTokens == 300)
    #expect(abs(totals.costUSD - 0.012) < 0.00001)
  }
}
