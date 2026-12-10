import BrokCore
import BrokEngines
import Foundation
import Testing
@testable import BrokHarness
@testable import BrokKit

@Suite("Unified Core/Engines and Kit/Harness parallels")
struct ArchitectureUnificationTests {
  @Test("BrokKit theme tokens and contrast share BrokCore canonical palette")
  func themePaletteShared() {
    #expect(ThemeTokens.dark.background == BrokThemeTokens.dark.background)
    #expect(ThemeTokens.dark.accent == BrokThemeTokens.dark.accent)
    #expect(ThemeTokens.light.background == BrokThemeTokens.light.background)
    #expect(ThemeTokens.light.danger == BrokThemeTokens.light.danger)
    #expect(ThemeTokens.dark.line == BrokThemeTokens.dark.line)
    #expect(ThemeTokens.dark.line.alpha == BrokThemeTokens.dark.line.opacity)
    #expect(Contrast.ratio(ThemeTokens.dark.ink, ThemeTokens.dark.background)
      == ThemeContrast.ratio(BrokThemeTokens.dark.ink, BrokThemeTokens.dark.background))
  }

  @Test("BrokKit provider templates share BrokCore ProviderSection, ProviderField, and validation")
  func providerTemplatesShared() {
    let section: BrokCore.ProviderSection = BrokKit.ProviderSection.enterprise
    let field: BrokCore.ProviderField = BrokKit.ProviderField.resource
    #expect(section == .enterprise)
    #expect(field == .resource)
    #expect(BrokKit.ProviderEntry.safeValue("my-resource") == ProviderAddressTemplate.safeValue("my-resource"))
    #expect(!BrokKit.ProviderEntry.safeValue("../evil"))
    let entry = BrokKit.ProviderEntry("azure", "Azure", .enterprise, "https://{resource}.openai.azure.com/openai/v1", fields: [.resource])
    #expect(entry.address([.resource: "demo"]) == "https://demo.openai.azure.com/openai/v1")
  }

  @Test("BrokKit WorkLedger shares BrokCore state-machine enums and limits")
  func workLedgerShared() {
    let kind: BrokCore.WorkLedger.Kind = BrokKit.WorkLedger.Kind.schedule
    let state: BrokCore.WorkLedger.State = BrokKit.WorkLedger.State.queued
    #expect(kind == .schedule)
    #expect(state.next == state.allowedTargets)
    #expect(BrokKit.WorkLedger.maxPayload == WorkLedgerLimits.maxPayload)
    #expect(BrokKit.WorkLedger.maxKey == WorkLedgerLimits.maxKey)
    #expect(BrokKit.WorkLedger.maxOwner == WorkLedgerLimits.maxOwner)
  }

  @Test("BrokKit PluginOAuth PKCE and RFC 8414 metadata URL delegate to BrokCore")
  func oauthPKCEShared() {
    let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
    #expect(PluginOAuth.challenge(verifier) == PKCEPair.challenge(verifier))
    let server = URL(string: "https://mcp.example.com/v1")!
    #expect(PluginOAuth.metadataURL(from: server) == OAuth21PKCEClient.metadataURL(from: server))
  }

  @Test("BrokHarness StopLadder, AntigravityDriver, and OpenCodeDriver delegate to BrokEngines")
  func harnessDelegatesToEngines() throws {
    #expect(BrokHarness.StopLadder.standard == BrokEngines.StopLadder.standard)
    #expect(BrokHarness.AntigravityDriver.arguments(folder: "/tmp/ws")
      == BrokEngines.AntigravityDriver.arguments(grantedWorkspaces: ["/tmp/ws"]))
    let config = BrokHarness.OpenCodeDriver.config(
      grant: HarnessGrant(mode: "project", edits: true, permission: .autoAcceptEdits),
      stable: "hello"
    )
    let json = try #require(JSONSerialization.jsonObject(with: Data(config.utf8)) as? [String: Any])
    #expect(json["$schema"] as? String == "https://opencode.ai/config.json")
    let permission = try #require(json["permission"] as? [String: Any])
    let readRules = try #require(permission["read"] as? [String: String])
    #expect(readRules == BrokEngines.OpenCodeDriver.envReadPermission)
  }

  @Test("BrokKit transparently re-exports BrokKitSupport utilities")
  func brokKitSupportReexported() {
    #expect("www.example.com".withoutWWW == "example.com")
    #expect(MacKey.parse("Cmd-Return")?.command == true)
    #expect(MacKey.named["return"] == 36)
  }
}
