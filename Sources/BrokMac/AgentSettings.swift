import BrokKit
import SwiftUI

/// Brok's own settings for agents (AgentSetting), plus updates and agent sign-ins: for Brok's
/// own agents (their settings tools, BrowserModel.perform) and paired outside agents
/// (OutsideAgents). Each caller has asked the door first.
@MainActor enum AgentSettings {
  static func call(_ tool: String, _ a: [String: Any]) throws -> [String: Any] {
    switch tool {
    case "settings_get":
      return ["settings": Dictionary(uniqueKeysWithValues: AgentSetting.allCases.map { ($0.rawValue, $0.show(stored($0))) })]
    case "settings_set": return try set(a["name"] as? String ?? "", a["value"] as? String ?? "")
    case "update": return try update(a["action"] as? String ?? "")
    case "agent_sign_in": return try signIn(a["agent"] as? String ?? "")
    default: throw BrokError.invalid("Unknown settings tool \(tool).")
    }
  }
  private static var defaults: UserDefaults { .standard }
  private static func stored(_ setting: AgentSetting) -> Any {
    switch setting {
    case .appearance: return AppearanceController.shared.preference.rawValue
    case .darkenPages: return defaults.object(forKey: "brok.darkPages") as? Bool ?? true
    case .textSize: return TextSizeController.shared.scale
    case .compact: return defaults.bool(forKey: "brok.compact")
    case .searchEngine: return defaults.string(forKey: "brok.searchEngine") ?? "DuckDuckGo"
    case .tabSleep: return defaults.integer(forKey: "brok.sleepMinutes")
    case .updateChecks: return Updates.shared.checksAutomatically
    case .updateInstalls: return Updates.shared.installsAutomatically
    case .talkShortcut: return defaults.string(forKey: RelayOrchestrator.summonKey) ?? RelayHotKey.summon
    case .talkPill: return RelayController.pillOn
    }
  }
  /// One setting as Settings shows it, in the words `set` takes (`setting_change`).
  static func value(_ setting: AgentSetting) -> String { setting.show(stored(setting)) }
  /// The values Settings shows on one page (`AgentSetting.page`), for `app_read`.
  static func values(on page: String) -> [String: String] {
    Dictionary(uniqueKeysWithValues: AgentSetting.allCases.filter { $0.page == page }.map { ($0.rawValue, $0.show(stored($0))) })
  }
  static func set(_ name: String, _ raw: String) throws -> [String: Any] {
    // Before the name is even looked up, so a setting added to AgentSetting later is refused too.
    guard !SettingsDenylist.refuses(name) else { throw BrokError.invalid(SettingsDenylist.refusal) }
    guard let setting = AgentSetting(rawValue: name) else {
      throw BrokError.invalid(
        "Unknown setting \(name). Settings: " + AgentSetting.allCases.map(\.rawValue).joined(separator: ", ") + ".")
    }
    guard let value = setting.parse(raw) else { throw BrokError.invalid("\(name) takes \(setting.choices).") }
    switch setting {
    case .appearance: AppearanceController.shared.set(AppearancePreference(stored: value as? String))
    case .darkenPages:
      try write(value, "brok.darkPages")
      NotificationCenter.default.post(name: Notification.Name("BrokDarkPagesChanged"), object: nil)
    case .textSize: TextSizeController.shared.set(value as? Double ?? TextSize.standard)
    case .compact: try write(value, "brok.compact")
    case .searchEngine: try write(value, "brok.searchEngine")
    case .tabSleep: try write(value, "brok.sleepMinutes")
    case .updateChecks, .updateInstalls:
      guard Updates.shared.isAvailable else { throw noFeed }
      let on = value as? Bool ?? false
      if setting == .updateChecks {
        Updates.shared.checksAutomatically = on
      } else {
        // Sparkle downloads by itself only while it also checks by itself.
        if on { Updates.shared.checksAutomatically = true }
        Updates.shared.installsAutomatically = on
      }
    case .talkShortcut:
      // Its stored key ends in "Key", which the denylist reads as a secret; a shortcut is not one.
      RelayOrchestrator.setSetting(value, forKey: RelayOrchestrator.summonKey)
      RelayController.shared?.install()
      var result: [String: Any] = ["setting": name, "value": setting.show(stored(setting))]
      if RelayController.shared?.summonTaken == true {
        result["note"] = "Another app already uses that shortcut, so it does not reach Brok. Pick another."
      } else if !RelayOrchestrator.enabled {
        result["note"] = "It works once Ask Brok from any app is on (Settings › Ask from any app)."
      }
      return result
    case .talkPill:
      try write(value, RelayController.pillKey)
      RelayController.shared?.install()
    }
    return ["setting": name, "value": setting.show(stored(setting))]
  }

  /// Every stored write a tool makes, checked against the denylist by its key as well.
  private static func write(_ value: Any, _ key: String) throws {
    guard !SettingsDenylist.refuses(key) else { throw BrokError.invalid(SettingsDenylist.refusal) }
    defaults.set(value, forKey: key)
  }

  private static let noFeed = BrokError.invalid(
    "Brok Bot updates are installed manually.")
  static func update(_ action: String) throws -> [String: Any] {
    let updates = Updates.shared
    guard updates.isAvailable else { throw noFeed }
    switch action {
    case "check":
      updates.check(interactive: false)
      return ["checking": true, "found": updates.pending ?? NSNull()]
    case "install":
      // No prompt, as the user chose; but the restart would stop running tasks, so they finish first (R14).
      let running = updates.activeTasks()
      guard running == 0 else {
        throw Blocked(
          "installing now would restart Brok and stop \(running) running task\(running == 1 ? "" : "s")",
          routes: .init("carry on; the downloaded update installs when Brok quits"))
      }
      if updates.installReady() { return ["installing": updates.pending ?? "the downloaded update", "restarts": true] }
      if updates.startDownloadIfPending() {
        return ["installing": false, "downloading": updates.pending ?? true, "note": "Brok is downloading and verifying the update from GitHub Releases. Run install again once ready or click Restart to update."]
      }
      updates.check(interactive: false)
      return ["installing": false, "checking": true, "note": "No update is downloaded yet. Brok is checking GitHub Releases for a newer version."]
    default: throw BrokError.invalid("update takes check or install.")
    }
  }

  static func signIn(_ name: String) throws -> [String: Any] {
    let key = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    guard
      let driver = HarnessDriver.allCases.first(where: {
        let shown = $0.displayName.lowercased()
        return key == $0.rawValue || key == shown || shown.hasPrefix(key + " ")
      })
    else {
      throw BrokError.invalid(
        "Unknown agent \(name). Agents: " + HarnessDriver.allCases.map(\.displayName).joined(separator: ", ") + ".")
    }
    guard HarnessRegistry.shared.snapshots[driver]?.installed == true else {
      throw BrokError.invalid("\(driver.displayName) is not installed on this Mac. Settings › Engines & models can install it.")
    }
    guard HarnessActions.shared.run(HarnessCommands.signIn(driver), driver: driver) != nil else {
      throw BrokError.invalid("Brok could not start the sign-in of \(driver.displayName).")
    }
    return ["signing_in": driver.displayName, "note": "A terminal window opened in Brok. The user finishes the sign-in there."]
  }
}
