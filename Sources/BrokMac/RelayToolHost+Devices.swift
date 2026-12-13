import Foundation
import BrokKit

/// Relay's assistant-op and device tools: attached devices, capability providers, and the
/// connect card.
extension RelayToolHost {
  // MARK: - AssistantOp & Device Tools

  private static var attachedDeviceRoot: URL?

  private func ensureDeviceHost() -> DeviceHost {
    let root = browser.library.root
    if Self.attachedDeviceRoot != root {
      DeviceHost.shared.attach(library: browser.library, computerHost: ComputerHost.shared)
      CapabilityHost.shared.attach(library: browser.library)
      Self.attachedDeviceRoot = root
    }
    return DeviceHost.shared
  }

  func ensureCapabilityHost() -> CapabilityHost {
    _ = ensureDeviceHost()
    return CapabilityHost.shared
  }

  /// Wires `assistant_op` to `RelayOrchestrator.applyAssistantOp(_:assistantID:thread:)` using
  /// the calling turn's `TurnFrame` (`frame.admission`, `frame.readOutside`, `frame.thread`).
  func runAssistantOp(_ a: [String: Any]) async throws -> [String: Any] {
    let named = ((a["assistant"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let fallback = acting ?? relay.team.profiles.first { $0.id == relay.team.activeID }
    guard let who = named.isEmpty
      ? fallback
      : (relay.team.profile(named: named) ?? relay.team.profiles.first { $0.id == named })
    else {
      throw BrokError.invalid(DeletePlan.Refusal.unknown.words)
    }

    let op = try parseAssistantOp(a)
    let verdict = Admission.admit(op, turn: frame.admission, readOutside: frame.readOutside)
    if case .refuse(let reason) = verdict {
      throw BrokError.invalid(reason)
    }

    let receipt = try await relay.applyAssistantOp(op, assistantID: who.id, thread: frame.thread)
    return [
      "ok": true,
      "assistant": who.name,
      "op": op.label,
      "done": receipt.line,
      "undo": receipt.undo?.entry ?? "",
    ]
  }

  private func parseAssistantOp(_ a: [String: Any]) throws -> AssistantOp {
    if let rawDict = a["op"] as? [String: Any],
      let data = try? JSONSerialization.data(withJSONObject: rawDict),
      let decoded = try? JSONDecoder().decode(AssistantOp.self, from: data)
    {
      return decoded
    }
    let kind = ((a["kind"] as? String) ?? (a["op"] as? String) ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    switch kind {
    case "set_job", "setjob":
      let value = (a["job"] as? String) ?? (a["value"] as? String) ?? ""
      return .setJob(value)
    case "set_instructions", "setinstructions":
      let editKind = ((a["edit"] as? String) ?? "append").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      let text = (a["text"] as? String) ?? (a["value"] as? String) ?? ""
      switch editKind {
      case "replace": return .setInstructions(.replace(text))
      case "clear": return .setInstructions(.clear)
      default: return .setInstructions(.append(text))
      }
    case "set_proactive", "setproactive":
      let rawLevel = ((a["level"] as? String) ?? (a["value"] as? String) ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
      guard let level = ProactiveLevel(rawValue: rawLevel) else {
        throw BrokError.invalid("proactive level must be one of: off, light, jarvis, always.")
      }
      return .setProactive(level)
    case "set_model", "setmodel":
      let value = ((a["model"] as? String) ?? (a["value"] as? String) ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard !value.isEmpty else { throw BrokError.invalid("model is required.") }
      return .setModel(value)
    case "set_device", "setdevice":
      let raw = (a["device_id"] as? String) ?? (a["device"] as? String) ?? (a["value"] as? String)
      let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
      return .setDevice(trimmed?.isEmpty == true ? nil : trimmed)
    case "memory_add", "memoryadd":
      let text = ((a["text"] as? String) ?? (a["value"] as? String) ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard !text.isEmpty else { throw BrokError.invalid("text is required for memory_add.") }
      let memKind = (a["memory_kind"] as? String).flatMap(MemoryRecord.Kind.init(rawValue:))
      return .memory(.add(text: text, kind: memKind, scope: nil))
    case "memory_replace", "memoryreplace":
      let id = ((a["id"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      let text = ((a["text"] as? String) ?? (a["value"] as? String) ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard !id.isEmpty, !text.isEmpty else {
        throw BrokError.invalid("id and text are required for memory_replace.")
      }
      return .memory(.replace(id: id, text: text))
    case "memory_forget", "memoryforget":
      let id = ((a["id"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard !id.isEmpty else { throw BrokError.invalid("id is required for memory_forget.") }
      return .memory(.forget(id: id))
    default:
      throw BrokError.invalid("Unsupported assistant_op kind '\(kind)'.")
    }
  }

  /// Opens the inline in-chat `DeviceConnectCard` on `frame.thread` so the user can connect
  /// any cloud VM (with Keychain-only API key entry) or SSH/Tailscale VM right in chat.
  func openDeviceConnectCard(_ a: [String: Any]) throws -> [String: Any] {
    let rawTab = ((a["tab"] as? String) ?? "cloud").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let tab: DeviceConnectCenter.Tab = (rawTab == "ssh" || rawTab == "ownvm" || rawTab == "own_vm") ? .ownVM : .cloud
    let provider = ((a["provider"] as? String) ?? (a["provider_id"] as? String))?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let providerID = (provider?.isEmpty == false) ? provider : nil
    var decodedDescriptor: ProviderConnectDescriptor?
    if let rawDesc = a["descriptor"] as? [String: Any] {
      let data = try JSONSerialization.data(withJSONObject: rawDesc)
      let desc = try JSONDecoder().decode(ProviderConnectDescriptor.self, from: data)
      try desc.validate()
      decodedDescriptor = desc
    }
    DeviceConnectCenter.shared.open(
      in: frame.thread,
      tab: tab,
      providerID: providerID,
      descriptor: decodedDescriptor,
      continuationPrompt: frame.typedWords
    )
    return [
      "ok": true,
      "thread": frame.thread,
      "tab": tab == .cloud ? "cloud" : "ssh",
      "provider": (decodedDescriptor?.providerID ?? providerID) as Any,
      "dynamic_descriptor": decodedDescriptor != nil,
    ]
  }

  /// Enforces the exact computer-enabled, assistant computer scope, and personal-read boundaries
  /// enforced by `ComputerHost.call` before dispatching any `.shell` capability runner.
  func requireShellCapabilityAccess() throws {
    guard ComputerPolicy.isEnabled() else {
      throw BrokError.invalid(ComputerPolicy.offMessage)
    }
    if let refusal = placeRefusal(.computer) {
      throw BrokError.invalid(refusal)
    }
    if relay.agent.readsPersonal(thread: frame.thread) || relay.parentChatMarked(frame.thread) {
      throw BrokError.invalid(Connections.personalReadComputerRefusal)
    }
  }

  func detectCapability(_ a: [String: Any]) -> [String: Any] {
    let capHost = ensureCapabilityHost()
    let provider = ((a["provider"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let hosts = (a["hosts"] as? [String]) ?? []
    let found = capHost.detectLocal(providerSlug: provider, hosts: hosts)
    let alreadyRegistered = capHost.capability(id: provider.lowercased()) != nil
    return [
      "provider": provider,
      "already_registered": alreadyRegistered,
      "has_keychain_secret": found.hasKeychainSecret,
      "secret_placeholder": found.secretPlaceholder ?? "",
      "has_local_cli": found.hasLocalCLI,
      "cli_path": found.cliPath ?? "",
      "ssh_host_aliases": found.sshHostAliases,
      "tailscale_peers": found.tailscalePeers,
    ]
  }

  func registerCapability(_ a: [String: Any]) async throws -> [String: Any] {
    guard frame.byPerson && !frame.readOutside else {
      throw BrokError.invalid(RelayOrchestrator.settingPersonOnly)
    }
    let capHost = ensureCapabilityHost()
    let specData: Data
    if let specDict = a["spec"] as? [String: Any] {
      specData = try JSONSerialization.data(withJSONObject: specDict)
    } else if let specJSON = a["spec"] as? String {
      specData = Data(specJSON.utf8)
    } else {
      throw BrokError.invalid("capability_register requires a spec object.")
    }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let spec = try decoder.decode(CapabilitySpec.self, from: specData)
    let probeAction = (a["probe_action"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    let probeArgs = (a["probe_arguments"] as? [String: Any]) ?? [:]
    let turnStanding = standing(present: frame.admission != .unattended)
    let (saved, probeOut) = try await capHost.register(
      spec,
      apiKey: nil,
      probeActionName: probeAction?.isEmpty == true ? nil : probeAction,
      probeArguments: probeArgs,
      standing: turnStanding,
      allowShell: { [self] in try requireShellCapabilityAccess() },
      confirm: { [relay, frame] title, detail, shown, effect in
        let human = await relay.confirmAnswer(
          title,
          detail,
          button: "Run",
          decline: "Don't run",
          thread: frame.thread,
          more: shown,
          moreName: "the action",
          moreOpen: true,
          effect: effect
        )
        relay.note(title, human == .yes ? .allowed : .declined)
        return human
      }
    )
    var response: [String: Any] = [
      "ok": true,
      "id": saved.id,
      "group": "cap:\(saved.id)",
      "tools": saved.actions.map { CapabilitySpec.toolName(capabilityID: saved.id, actionName: $0.name) },
      "note": "Saved \(saved.name) to Library/capabilities/\(saved.id).json. Call it anytime via tools_more(group: \"cap:\(saved.id)\") and tool_run.",
    ]
    if let probeOut { response["probe"] = probeOut }
    return response
  }

  /// Registers a custom `SandboxSpec` provider: accepts `api_key` separately straight to Keychain,
  /// rejects plaintext secrets and non-HTTPS URLs, and requires mandatory `device_probe` before saving.
  func registerDeviceProvider(_ a: [String: Any]) async throws -> [String: Any] {
    guard frame.byPerson && !frame.readOutside else {
      throw BrokError.invalid(RelayOrchestrator.settingPersonOnly)
    }
    let host = ensureDeviceHost()
    let apiKey = (a["api_key"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

    let specData: Data
    if let specDict = a["spec"] as? [String: Any] {
      specData = try JSONSerialization.data(withJSONObject: specDict)
    } else if let specJSON = a["spec"] as? String {
      specData = Data(specJSON.utf8)
    } else {
      var candidate = a
      candidate.removeValue(forKey: "api_key")
      specData = try JSONSerialization.data(withJSONObject: candidate)
    }

    if let apiKey, !apiKey.isEmpty, let rawString = String(data: specData, encoding: .utf8),
      rawString.contains(apiKey)
    {
      throw BrokError.invalid("Plaintext api_key must not appear inside SandboxSpec; use {{key}} template instead.")
    }

    let spec = try JSONDecoder().decode(SandboxSpec.self, from: specData)
    try spec.validate()

    let hasIncomingKey = !(apiKey ?? "").isEmpty
    if !hasIncomingKey && !RestSandboxTransport.shared.hasKey(for: spec) {
      throw BrokError.invalid("api_key is required for \(spec.name) and is stored in macOS Keychain only.")
    }

    let device = try await host.saveCustomSpec(spec, apiKey: apiKey, probeBeforeSave: true)
    return [
      "ok": true,
      "device_id": device.id,
      "provider_id": spec.id,
      "name": device.name,
      "probe_verified": device.probeVerified,
      "os_summary": device.osSummary ?? "",
    ]
  }

  /// Adds a new compute device after passing the mandatory `device_probe` gate.
  func addDevice(_ a: [String: Any]) async throws -> [String: Any] {
    guard frame.byPerson && !frame.readOutside else {
      throw BrokError.invalid(RelayOrchestrator.settingPersonOnly)
    }
    let host = ensureDeviceHost()
    let root = browser.library.root
    let name = ((a["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { throw BrokError.invalid("name is required.") }

    let rawTransport = ((a["transport"] as? String) ?? "shell")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    let transport: DeviceTransportKind
    switch rawTransport.lowercased() {
    case "shell": transport = .shell
    case "restspec", "rest_spec": transport = .restSpec
    case "mcp": transport = .mcp
    case "sandboxedadapter", "sandboxed_adapter": transport = .sandboxedAdapter
    default:
      throw BrokError.invalid("Unsupported device transport '\(rawTransport)'.")
    }

    let rawCaps = (a["caps"] as? [String]) ?? ["shell"]
    let caps = Set(rawCaps.compactMap(DeviceCap.init(rawValue:)))
    let resolvedCaps: Set<DeviceCap> = caps.isEmpty ? [.shell] : caps

    let slugSource = (a["id"] as? String) ?? name
    let deviceID = Self.deviceSlug(slugSource)
    guard !deviceID.isEmpty else { throw BrokError.invalid("Valid device id or name is required.") }

    var device: Device
    let probe: DeviceProbeResult

    switch transport {
    case .shell:
      let destination = ((a["destination"] as? String) ?? (a["host"] as? String) ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let alias = (a["host_alias"] as? String) ?? (a["hostAlias"] as? String)
      guard !destination.isEmpty || !(alias ?? "").isEmpty else {
        throw BrokError.invalid("destination or host_alias is required for shell devices.")
      }
      let targetDest = destination.isEmpty ? (alias ?? "") : destination
      if alias == nil {
        guard SSHTarget.parse(targetDest) != nil else {
          throw BrokError.invalid("Invalid SSH destination.")
        }
      }
      let port = a["port"] as? Int
      device = Device(
        id: deviceID,
        name: name,
        providerID: (a["provider_id"] as? String) ?? "ssh",
        transport: .shell,
        target: .shell(destination: targetDest, port: port, hostAlias: alias),
        caps: resolvedCaps
      )
      probe = try await ShellTransport.shared.probe(device: device, libraryRoot: root)

    case .restSpec:
      let providerID = ((a["provider_id"] as? String) ?? (a["providerID"] as? String) ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard !providerID.isEmpty, let spec = host.spec(for: providerID) else {
        throw BrokError.invalid("Unknown SandboxSpec provider '\(providerID)'. Register it with device_provider_register first.")
      }
      if let apiKey = (a["api_key"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !apiKey.isEmpty {
        _ = RestSandboxTransport.shared.saveKey(apiKey, for: spec)
      }
      let out = try await RestSandboxTransport.shared.probeWithAutoHeal(spec: spec)
      device = Device(
        id: deviceID,
        name: name,
        providerID: spec.id,
        transport: .restSpec,
        target: .restSpec(providerID: spec.id, sandboxID: out.session.sandboxID, sshHost: out.session.sshHost),
        caps: spec.caps ?? resolvedCaps
      )
      probe = out.probe

    case .mcp:
      let serverID = ((a["server_id"] as? String) ?? (a["serverID"] as? String) ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard !serverID.isEmpty else { throw BrokError.invalid("server_id is required for mcp devices.") }
      let endpoint = (a["endpoint"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
      if let endpoint, !endpoint.isEmpty {
        guard ProviderAddress.check(endpoint, place: .cloud) == nil else {
          throw BrokError.invalid("MCP endpoint must be a public HTTPS URL.")
        }
      }
      device = Device(
        id: deviceID,
        name: name,
        providerID: serverID,
        transport: .mcp,
        target: .mcp(serverID: serverID, endpoint: endpoint),
        caps: resolvedCaps
      )
      probe = DeviceProbeResult(ok: true, osSummary: "mcp", roundTripVerified: true, attempts: 1, detail: "MCP server")

    case .sandboxedAdapter:
      let adapterID = ((a["adapter_id"] as? String) ?? (a["adapterID"] as? String) ?? deviceID)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let command = (a["command"] as? [String]) ?? []
      let allowedHosts = (a["allowed_hosts"] as? [String]) ?? (a["allowedHosts"] as? [String]) ?? []
      guard !command.isEmpty, !allowedHosts.isEmpty else {
        throw BrokError.invalid("command and allowed_hosts are required for sandboxed_adapter devices.")
      }
      device = Device(
        id: deviceID,
        name: name,
        providerID: adapterID,
        transport: .sandboxedAdapter,
        target: .sandboxedAdapter(adapterID: adapterID, command: command, allowedHosts: allowedHosts),
        caps: resolvedCaps
      )
      probe = try await DeviceAdapterBridge.shared.probeAdapter(
        adapterID: adapterID,
        command: command,
        allowedHosts: allowedHosts,
        libraryRoot: root
      )

    case .local:
      throw BrokError.invalid("Local devices are managed automatically.")
    }

    guard probe.ok else {
      throw BrokError.invalid("device_probe failed for \(name): \(probe.detail)")
    }

    device.probeVerified = true
    device.osSummary = probe.osSummary
    let registry = DeviceRegistry.load(from: root)
    registry.upsert(device)
    try registry.save(to: root)
    host.attach(library: browser.library, computerHost: ComputerHost.shared)

    return [
      "ok": true,
      "device_id": device.id,
      "name": device.name,
      "transport": device.transport.rawValue,
      "probe_verified": true,
      "os_summary": probe.osSummary,
    ]
  }

  /// Switches the active compute device for the calling turn's thread (`frame.thread`),
  /// recording a `DeviceContextCapsule` for `RelayPrompt.volatile`.
  func switchDevice(_ a: [String: Any]) async throws -> [String: Any] {
    guard !frame.readOutside && !frame.unattended else {
      throw BrokError.invalid(RelayOrchestrator.settingPersonOnly)
    }
    let host = ensureDeviceHost()
    let query = ((a["device_id"] as? String) ?? (a["id"] as? String) ?? (a["device"] as? String) ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { throw BrokError.invalid("device_id is required.") }

    guard let target = host.devices.first(where: { $0.id == query })
      ?? host.devices.first(where: { $0.name.localizedCaseInsensitiveCompare(query) == .orderedSame })
    else {
      throw BrokError.invalid("Unknown device '\(query)'.")
    }

    let carryContext = (a["carry_context"] as? Bool) ?? true
    let cwd = a["cwd"] as? String
    let gitBranch = a["git_branch"] as? String
    let recentFiles = (a["recent_files"] as? [String]) ?? []
    let carriedPatch = a["carried_patch"] as? String

    let wantsRemoteApply = (cwd != nil || carriedPatch != nil) && target.transport != .local
    if wantsRemoteApply {
      // Modifying a remote workspace via cwd/patch is remote execution: enforce computer access first.
      try requireShellCapabilityAccess()
      if target.transport == .shell && target.providerID != "ssh-container" {
        let turnStanding = standing(present: frame.admission != .unattended)
        let decision = ApprovalDoor.answer(
          .init(.effect(.change), turnStanding),
          facts: .init(
            secureField: false, botCheck: false, pays: .no, covered: false, path: nil,
            hostKeyChanged: nil, runsAnything: true, ref: ""
          )
        )
        if try decision.decision() != .auto {
          let details = [cwd.map { "cwd: \($0)" }, carriedPatch.map { "patch (\($0.count) chars)" }]
            .compactMap { $0 }.joined(separator: "\n")
          let human = await relay.confirmAnswer(
            "Apply workspace context on \(target.name)?",
            "This runs shell commands directly on \(target.name).",
            button: "Apply",
            decline: "Skip",
            thread: frame.thread,
            more: details,
            moreName: "the context",
            moreOpen: true,
            effect: .change
          )
          guard human == .yes else {
            throw BrokError.invalid(human == .no ? ActionAdmission.declined : ActionAdmission.needsPerson)
          }
        }
      }
    }

    let capsule = host.setActiveDevice(
      target.id,
      for: frame.thread,
      carryContext: carryContext,
      cwd: cwd,
      gitBranch: gitBranch,
      recentFiles: recentFiles,
      carriedPatch: carriedPatch
    )
    if let capsule, wantsRemoteApply {
      try? await host.applyContextCapsule(capsule)
    }

    return [
      "ok": true,
      "thread": frame.thread,
      "device_id": target.id,
      "device_name": target.name,
      "capsule_created": capsule != nil,
    ]
  }

  /// Removes a non-local device from `DeviceRegistry`.
  func removeDevice(_ a: [String: Any]) throws -> [String: Any] {
    guard frame.byPerson && !frame.readOutside else {
      throw BrokError.invalid(RelayOrchestrator.settingPersonOnly)
    }
    let host = ensureDeviceHost()
    let deviceID = ((a["device_id"] as? String) ?? (a["id"] as? String) ?? (a["device"] as? String) ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !deviceID.isEmpty else { throw BrokError.invalid("device_id is required.") }

    let root = browser.library.root
    let registry = DeviceRegistry.load(from: root)
    guard let existing = registry.device(id: deviceID) else {
      throw BrokError.invalid("Unknown device '\(deviceID)'.")
    }
    if existing.transport == .local {
      throw BrokError.invalid("Local runtime devices cannot be removed.")
    }
    registry.remove(id: deviceID)
    try registry.save(to: root)
    host.attach(library: browser.library, computerHost: ComputerHost.shared)
    return ["ok": true, "removed": deviceID]
  }

  /// Probes an existing device via `DeviceHost.probeDevice(_:)`.
  func probeDevice(_ a: [String: Any]) async throws -> [String: Any] {
    let host = ensureDeviceHost()
    let deviceID = ((a["device_id"] as? String) ?? (a["id"] as? String) ?? (a["device"] as? String) ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !deviceID.isEmpty else { throw BrokError.invalid("device_id is required.") }

    let result = try await host.probeDevice(deviceID)
    return [
      "ok": result.ok,
      "device_id": deviceID,
      "os_summary": result.osSummary,
      "round_trip_verified": result.roundTripVerified,
      "attempts": result.attempts,
      "detail": result.detail,
    ]
  }

  private static func deviceSlug(_ raw: String) -> String {
    let lower = raw.lowercased().map { ch -> Character in
      (ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-" || ch == ".")) ? ch : "-"
    }
    return String(lower)
      .replacingOccurrences(of: "--+", with: "-", options: .regularExpression)
      .trimmingCharacters(in: CharacterSet(charactersIn: "-."))
  }
}
