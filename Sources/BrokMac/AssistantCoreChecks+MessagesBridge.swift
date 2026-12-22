#if DEBUG
import BrokKit
import Foundation

extension AssistantCoreChecks {
  static func messagesBridgeRoute(_ check: Check) throws {
    try MainActor.assumeIsolated {
      let files = FileManager.default
      let root = files.temporaryDirectory.appendingPathComponent("brok-messages-route-" + UUID().uuidString)
      try files.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      defer { try? files.removeItem(at: root) }
      let browser = try BrowserModel(root: root)
      let agent = AgentModel(browser: browser, discoverProviders: false)
      let relay = RelayOrchestrator.start(agent: agent, browser: browser)
      defer { RelayOrchestrator.releaseForChecks(relay) }
      let driver = HarnessDriver.antigravity
      let provider = Provider(driver)
      let registry = HarnessRegistry.shared
      let saved = registry.snapshot(provider)
      defer { registry.assume(driver, saved) }
      var fixture = HarnessSnapshot(instance: HarnessInstance(driver: driver), status: .ready)
      fixture.installed = true
      fixture.path = "/usr/bin/true"
      fixture.models = [
        HarnessModel(id: "fixture-one", name: "Fixture One", options: [.effort(["medium", "high"])]),
        HarnessModel(id: "fixture-two", name: "Fixture Two"),
        HarnessModel(id: "fixture-side", name: "Fixture Side"),
      ]
      registry.assume(driver, fixture)
      agent.pin(provider, executable: "/usr/bin/true")
      let main = RelayProfile(
        id: RelayTeam.mainID, name: RelayTeam.mainName,
        route: AssistantRoute(provider: provider.rawValue, model: "fixture-one", effort: "high"))
      let other = RelayProfile(name: "Another bot", route: AssistantRoute(provider: provider.rawValue, model: "fixture-side"))
      relay.team = RelayTeam(profiles: [main, other], activeID: other.id)
      let routed = relay.messagesBridgeEngine(nil)
      try check(routed.provider == provider && routed.model == "fixture-one" && routed.effort == "high",
        "Messages uses Babbage's selected model and effort while another bot is visible")

      _ = relay.setProfileRoute(main.id, AssistantRoute(provider: provider.rawValue, model: "fixture-two"))
      try check(relay.messagesBridgeEngine(nil).model == "fixture-two" && relay.team.activeID == other.id,
        "Messages picks up Babbage's changed model without switching the active chat")
    }
  }
}
#endif
