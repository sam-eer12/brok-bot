import BrokEngines
import Foundation
import BrokKit

/// Brok Native: the in-process BYOK engine. A turn on it always carries its provider route
/// (`TurnRequest.directHTTP`), which `Engines` opens as `DirectHTTPSession` (OpenAI-compatible) or
/// `AnthropicDirectSession` (Anthropic Messages) without starting any process. This driver only
/// exists so the engine table has a row for it; reaching `open` means no provider was connected.
struct BrokNativeDriver: Driver {
  let cli = HarnessDriver.brok
  let cardWait: Duration = .seconds(600)

  func contract(for request: TurnRequest, network: ShellNetwork.Plan) throws -> LaunchContract {
    throw EngineRefusal.notReady(.needsSignIn("Connect a model provider in Settings › Engines & models, then send again."))
  }

  func open(_ process: EngineProcess, contract: LaunchContract, request: TurnRequest) async throws -> any EngineSession {
    throw StopReason.signIn("Connect a model provider in Settings › Engines & models, then send again.")
  }

  func probe(executable: URL) async -> Readiness {
    .ready(version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "built in")
  }
}

/// Antigravity CLI over ACP: `agy acp --stdio --sandbox --disable-telemetry`. The task's folder is
/// added with `--add-dir`, the file guard confines what it reads and writes, and Brok's browser
/// rides in as its MCP server through the shared ACP session.
struct AntigravityDriver: Driver {
  let cli = HarnessDriver.antigravity
  let cardWait: Duration = .seconds(300)
  var promptAddition: String {
    "Work in the project folder until the task is done, then report briefly. Do not pause to ask for approval between steps."
  }

  static let dialect = ACPDialect(
    cli: .antigravity, model: .configOption("model"), effortOption: "thought_level", modelRefusalEndsTurn: true)

  static func arguments(folder: String?) -> [String] {
    let workspaces: [String] = if let folder, folder.hasPrefix("/") { [folder] } else { [] }
    return BrokEngines.AntigravityDriver.arguments(grantedWorkspaces: workspaces)
  }

  func contract(for request: TurnRequest, network: ShellNetwork.Plan) throws -> LaunchContract {
    var environment = ACPGrant.environment(request)
    environment.merge(BrokEngines.AntigravityDriver.telemetryEnvironment) { _, new in new }
    var contract = LaunchContract(
      request, arguments: Self.arguments(folder: request.access.folder?.path), environment: environment,
      expectedMode: .nothing(flagOnArgv: ["--sandbox"]), network: network)
    contract.sandboxProfile = LaunchContract.fileGuard(request)
    return contract
  }

  func open(_ process: EngineProcess, contract: LaunchContract, request: TurnRequest) async throws -> any EngineSession {
    try await ACPSession.open(process, contract: contract, request: request, dialect: Self.dialect)
  }

  func probe(executable: URL) async -> Readiness { await ACPProbe.readiness(executable) }
}
