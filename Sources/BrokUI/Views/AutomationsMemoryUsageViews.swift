import BrokCore
import SwiftUI

public struct TodayView: View {
  @Bindable public var state: BrokAppState
  public var palette: ThemePalette

  public init(state: BrokAppState, palette: ThemePalette) {
    self.state = state
    self.palette = palette
  }

  public var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        HStack(spacing: 14) {
          BrokStageView(state: state.visualState, tint: .sky, size: 48)
          VStack(alignment: .leading, spacing: 4) {
            Text("Today with Brok")
              .font(.system(size: 22, weight: .semibold))
              .foregroundStyle(palette.ink)
            Text("\(state.workspace.agents.count) agents · \(state.workspace.schedules.count) schedules · \(state.pendingApprovals.count) needs you")
              .font(.system(size: 13))
              .foregroundStyle(palette.secondary)
          }
          Spacer()
        }

        if !state.missedSchedules.isEmpty {
          VStack(alignment: .leading, spacing: 8) {
            Text("Missed While Asleep")
              .font(.headline)
              .foregroundStyle(palette.warning)
            ForEach(state.missedSchedules, id: \.scheduleID) { item in
              HStack {
                Text(item.name)
                Spacer()
                Button("Run Now") {
                  Task { await state.sendMessage("Run scheduled routine: \(item.name)") }
                }
              }
              .padding(10)
              .background(palette.panel, in: RoundedRectangle(cornerRadius: UIStyle.rowRadius))
            }
          }
        }

        VStack(alignment: .leading, spacing: 8) {
          Text("Quick Actions")
            .font(.headline)
            .foregroundStyle(palette.ink)
          HStack(spacing: 10) {
            Button("Open Brok Chat") { state.selectedSection = .chat }
            Button("Swarm Board") { state.selectedSection = .swarm }
            Button("Setup Onboarding") { state.showOnboarding = true }
            Button("Check for Updates") {
              Task { await state.updateManager.checkForUpdates(userInitiated: true) }
            }
          }
        }
      }
      .frame(maxWidth: UIStyle.listWidth, alignment: .leading)
      .frame(maxWidth: .infinity)
      .padding(28)
    }
  }
}

public struct AutomationsView: View {
  @Bindable public var state: BrokAppState
  public var palette: ThemePalette

  @State private var name = ""
  @State private var cron = "0 9 * * 1-5"
  @State private var prompt = ""

  public init(state: BrokAppState, palette: ThemePalette) {
    self.state = state
    self.palette = palette
  }

  public var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        Text("Automations & Schedules")
          .font(.system(size: 20, weight: .semibold))
          .foregroundStyle(palette.ink)

        VStack(alignment: .leading, spacing: 10) {
          Text("Create Routine").font(.headline)
          TextField("Routine Name", text: $name)
          TextField("5-field Cron (e.g. 0 9 * * 1-5)", text: $cron)
          TextField("Prompt", text: $prompt)
          Button("Add Schedule") {
            let def = ScheduleDefinition(
              name: name.isEmpty ? "Daily Brief" : name,
              cronExpression: cron,
              prompt: prompt.isEmpty ? "Summarize my morning inbox and calendar." : prompt
            )
            name = ""
            prompt = ""
            Task { await state.upsertSchedule(def) }
          }
          .buttonStyle(.borderedProminent)
        }
        .padding(14)
        .background(palette.panel, in: RoundedRectangle(cornerRadius: UIStyle.panelRadius))
        .overlay(RoundedRectangle(cornerRadius: UIStyle.panelRadius).stroke(palette.hairline, lineWidth: 0.5))

        ForEach(state.workspace.schedules) { sched in
          HStack {
            VStack(alignment: .leading, spacing: 4) {
              HStack {
                Text(sched.name).font(.headline)
                if sched.needsAttention {
                  Text("Needs You").font(.caption2.bold()).foregroundStyle(palette.warning)
                }
              }
              Text("\(sched.cronExpression) — \(sched.prompt)")
                .font(.caption)
                .foregroundStyle(palette.secondary)
            }
            Spacer()
            Toggle("", isOn: Binding(
              get: { sched.enabled },
              set: { val in Task { await state.toggleSchedule(id: sched.id, enabled: val) } }
            ))
            .labelsHidden()
            Button(role: .destructive) {
              Task { await state.deleteSchedule(id: sched.id) }
            } label: {
              Image(systemName: "trash")
            }
          }
          .padding(12)
          .background(palette.panel, in: RoundedRectangle(cornerRadius: UIStyle.rowRadius))
        }
      }
      .frame(maxWidth: UIStyle.listWidth, alignment: .leading)
      .frame(maxWidth: .infinity)
      .padding(28)
    }
  }
}

public struct MemoryAndSkillsView: View {
  @Bindable public var state: BrokAppState
  public var palette: ThemePalette

  @State private var searchQuery = ""

  public init(state: BrokAppState, palette: ThemePalette) {
    self.state = state
    self.palette = palette
  }

  public var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        Text("Memory & Skills")
          .font(.system(size: 20, weight: .semibold))
          .foregroundStyle(palette.ink)

        HStack {
          TextField("Search 5-area memory (FTS5)…", text: $searchQuery)
            .textFieldStyle(.roundedBorder)
            .onSubmit { Task { await state.refreshMemory(query: searchQuery) } }
          Button("Search") {
            Task { await state.refreshMemory(query: searchQuery) }
          }
        }

        Text("Curated Memory (\(state.memoryEntries.count))")
          .font(.headline)
        ForEach(state.memoryEntries) { entry in
          HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
              Text("\(entry.area.rawValue)/\(entry.slug) [\(entry.status.rawValue)]")
                .font(.subheadline.bold())
              Text(entry.body)
                .font(.callout)
                .foregroundStyle(palette.secondary)
            }
            Spacer()
            Button("Archive") {
              Task { await state.archiveMemory(id: entry.id) }
            }
          }
          .padding(12)
          .background(palette.panel, in: RoundedRectangle(cornerRadius: UIStyle.rowRadius))
        }

        Text("Bundled & Learned Skills (\(state.bundledSkills.count + state.learnedSkills.count))")
          .font(.headline)
        ForEach(state.bundledSkills) { skill in
          VStack(alignment: .leading, spacing: 4) {
            Text(skill.name).font(.subheadline.bold())
            Text(skill.description).font(.caption).foregroundStyle(palette.secondary)
          }
          .padding(10)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(palette.panel, in: RoundedRectangle(cornerRadius: UIStyle.rowRadius))
        }
      }
      .frame(maxWidth: UIStyle.listWidth, alignment: .leading)
      .frame(maxWidth: .infinity)
      .padding(28)
    }
  }
}

public struct AppsAndVaultView: View {
  @Bindable public var state: BrokAppState
  public var palette: ThemePalette

  @State private var selectedProviderID = "anthropic"
  @State private var apiKeyInput = ""
  @State private var modelIDInput = "claude-sonnet-4-20250514"
  @State private var composioKeyInput = ""
  @State private var mcpServerURLInput = ""
  @State private var mcpServerNameInput = ""
  @State private var statusMessage: String?

  public init(state: BrokAppState, palette: ThemePalette) {
    self.state = state
    self.palette = palette
  }

  public var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        Text("Apps, BYOK Providers & Vault")
          .font(.system(size: 20, weight: .semibold))
          .foregroundStyle(palette.ink)

        VStack(alignment: .leading, spacing: 10) {
          Text("Connect BYOK Model Provider (Keychain Only)").font(.headline)
          Picker("Provider", selection: $selectedProviderID) {
            ForEach(ProviderTable.entries) { entry in
              Text(entry.name).tag(entry.id)
            }
          }
          SecureField("API Key (stored strictly in macOS Keychain)", text: $apiKeyInput)
          TextField("Model ID", text: $modelIDInput)

          HStack {
            Button("Save Connection") {
              guard let entry = ProviderTable.entry(id: selectedProviderID) else { return }
              Task {
                do {
                  try await state.addBYOKConnection(entry: entry, apiKey: apiKeyInput, modelID: modelIDInput)
                  apiKeyInput = ""
                  statusMessage = "Saved \(entry.name) connection."
                } catch {
                  statusMessage = error.localizedDescription
                }
              }
            }
            .buttonStyle(.borderedProminent)

            Button("Detect Local Ollama / LM Studio") {
              Task { await state.detectLocalModelServers() }
            }
          }
        }
        .padding(14)
        .background(palette.panel, in: RoundedRectangle(cornerRadius: UIStyle.panelRadius))
        .overlay(RoundedRectangle(cornerRadius: UIStyle.panelRadius).stroke(palette.hairline, lineWidth: 0.5))

        VStack(alignment: .leading, spacing: 10) {
          Text("Native macOS Connectors & MCP / BYO Composio").font(.headline)
          Text("• Mail, Calendar, Reminders, Messages & Granted Local Files are registered with Smart Trust.")
            .font(.caption)
            .foregroundStyle(palette.secondary)

          HStack {
            SecureField("BYO Composio API Key", text: $composioKeyInput)
            Button(state.composioConnected ? "Connected" : "Connect Composio") {
              Task {
                do {
                  try await state.saveComposioAPIKey(composioKeyInput)
                  composioKeyInput = ""
                  statusMessage = "Connected BYO Composio."
                } catch {
                  statusMessage = error.localizedDescription
                }
              }
            }
          }

          HStack {
            TextField("MCP Server Name", text: $mcpServerNameInput)
            TextField("https://mcp.example.com/mcp", text: $mcpServerURLInput)
            Button("Add MCP") {
              guard let url = URL(string: mcpServerURLInput), !mcpServerNameInput.isEmpty else { return }
              let name = mcpServerNameInput
              Task {
                do {
                  try await state.connectHTTPMCP(serverID: name.lowercased(), name: name, endpointURL: url)
                  mcpServerNameInput = ""
                  mcpServerURLInput = ""
                  statusMessage = "Synced MCP server \(name)."
                } catch {
                  statusMessage = error.localizedDescription
                }
              }
            }
          }
          if let statusMessage {
            Text(statusMessage).font(.caption).foregroundStyle(palette.accent)
          }
        }
        .padding(14)
        .background(palette.panel, in: RoundedRectangle(cornerRadius: UIStyle.panelRadius))
        .overlay(RoundedRectangle(cornerRadius: UIStyle.panelRadius).stroke(palette.hairline, lineWidth: 0.5))

        VStack(alignment: .leading, spacing: 8) {
          Text("Coding Harnesses (ACP)").font(.headline)
          Text("Antigravity CLI (agy): \(state.antigravityBinaryPath ?? "Not detected")")
            .font(.callout)
          Text("OpenCode CLI (opencode): \(state.openCodeBinaryPath ?? "Not detected")")
            .font(.callout)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.panel, in: RoundedRectangle(cornerRadius: UIStyle.panelRadius))

        if !state.localServers.isEmpty {
          VStack(alignment: .leading, spacing: 6) {
            Text("Local Servers").font(.headline)
            ForEach(state.localServers) { srv in
              Text("\(srv.name) (\(srv.baseURL)): \(srv.reachable ? "Reachable (\(srv.models.count) models)" : "Offline")")
                .font(.caption)
            }
          }
          .padding(14)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(palette.panel, in: RoundedRectangle(cornerRadius: UIStyle.panelRadius))
        }
      }
      .frame(maxWidth: UIStyle.listWidth, alignment: .leading)
      .frame(maxWidth: .infinity)
      .padding(28)
    }
  }
}

public struct UsageDashboardView: View {
  @Bindable public var state: BrokAppState
  public var palette: ThemePalette

  public init(state: BrokAppState, palette: ThemePalette) {
    self.state = state
    self.palette = palette
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text("Usage & Cost Ledger")
          .font(.system(size: 20, weight: .semibold))
        Spacer()
        Button("Refresh") { Task { await state.refreshUsage() } }
      }

      HStack(spacing: 16) {
        statCard("API Calls", value: "\(state.usageTotals.calls)")
        statCard("Input Tokens", value: "\(state.usageTotals.inputTokens)")
        statCard("Output Tokens", value: "\(state.usageTotals.outputTokens)")
        statCard("Estimated USD", value: String(format: "$%.4f", state.usageTotals.costUSD))
      }
      Spacer()
    }
    .frame(maxWidth: UIStyle.cardsWidth, alignment: .leading)
    .frame(maxWidth: .infinity)
    .padding(28)
  }

  private func statCard(_ title: String, value: String) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(title).font(.caption).foregroundStyle(palette.secondary)
      Text(value).font(.title3.bold()).foregroundStyle(palette.ink)
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(palette.panel, in: RoundedRectangle(cornerRadius: UIStyle.panelRadius))
    .overlay(RoundedRectangle(cornerRadius: UIStyle.panelRadius).stroke(palette.hairline, lineWidth: 0.5))
  }
}

/// Serein-style 2-column Settings view for Brok Bot with deep-linkable categories
/// (`General`, `Providers & Models`, `Connectors & MCP`, `Computer & VMs`, `Voice & Shortcuts`, `Updates`).
public struct SettingsView: View {
  @Bindable public var state: BrokAppState
  public var palette: ThemePalette

  public init(state: BrokAppState, palette: ThemePalette) {
    self.state = state
    self.palette = palette
  }

  public var body: some View {
    HStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 4) {
        Text("Settings")
          .font(.system(size: 16, weight: .semibold))
          .foregroundStyle(palette.ink)
          .padding(.horizontal, 12)
          .padding(.vertical, 12)

        ForEach(SettingsCategory.allCases) { category in
          let selected = state.selectedSettingsCategory == category
          Button {
            state.selectedSettingsCategory = category
          } label: {
            HStack(spacing: 10) {
              Image(systemName: category.systemImage)
                .font(.system(size: 13))
                .frame(width: 18)
              Text(category.title)
                .font(.system(size: 13, weight: selected ? .medium : .regular))
              Spacer()
            }
            .foregroundStyle(selected ? palette.ink : palette.secondary)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(selected ? palette.selected : .clear, in: RoundedRectangle(cornerRadius: UIStyle.rowRadius))
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        }
        Spacer()
      }
      .padding(10)
      .frame(width: 220)
      .background(palette.sidebar.opacity(0.6))

      Rectangle().fill(palette.hairline).frame(width: 0.5)

      ScrollView {
        VStack(alignment: .leading, spacing: 20) {
          switch state.selectedSettingsCategory {
          case .general:
            generalSettingsSection
          case .providers:
            AppsAndVaultView(state: state, palette: palette)
          case .connectors:
            connectorsSettingsSection
          case .computer:
            computerSettingsSection
          case .voice:
            voiceSettingsSection
          case .updates:
            BrokUpdatesSettingsView(
              updates: state.updateManager,
              activeTaskCount: state.workspace.activeTurnIDs.count,
              palette: palette
            )
          }
        }
        .frame(maxWidth: UIStyle.listWidth, alignment: .leading)
        .frame(maxWidth: .infinity)
        .padding(28)
      }
    }
  }

  private var generalSettingsSection: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text("General").font(.system(size: 20, weight: .semibold)).foregroundStyle(palette.ink)

      VStack(alignment: .leading, spacing: 12) {
        Text("Appearance").font(.headline)
        Picker("Appearance", selection: $state.appearancePreference) {
          ForEach(AppearancePreference.allCases) { pref in
            Text(pref.label).tag(pref)
          }
        }
        .pickerStyle(.segmented)

        Divider()

        Toggle("Keep Mac awake while tasks or schedules run (AC power)", isOn: $state.keepAwakeWhileWorking)

        Divider()

        HStack {
          Text("Runtime Seam")
          Spacer()
          Text({
            switch state.runtime.kind {
            case .localMac: return "Local In-Process Swift"
            case .remoteCloud(let url): return "Remote Cloud (\(url.host ?? url.absoluteString))"
            }
          }())
          .foregroundStyle(palette.secondary)
        }
      }
      .padding(14)
      .background(palette.panel, in: RoundedRectangle(cornerRadius: UIStyle.panelRadius))
      .overlay(RoundedRectangle(cornerRadius: UIStyle.panelRadius).stroke(palette.hairline, lineWidth: 0.5))
    }
  }

  private var connectorsSettingsSection: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Connectors & MCP").font(.system(size: 20, weight: .semibold)).foregroundStyle(palette.ink)
      VStack(alignment: .leading, spacing: 8) {
        Text("macOS Bridges: Mail, Calendar, Reminders, Messages, Local Files (Smart Trust gated)")
          .font(.callout)
        Text("BYO Composio: \(state.composioConnected ? "Connected" : "Not configured")")
          .font(.callout)
          .foregroundStyle(palette.secondary)
        Text("Connected MCP Servers: \(state.connectedMCPServers.isEmpty ? "None" : state.connectedMCPServers.joined(separator: ", "))")
          .font(.callout)
          .foregroundStyle(palette.secondary)
      }
      .padding(14)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(palette.panel, in: RoundedRectangle(cornerRadius: UIStyle.panelRadius))
    }
  }

  private var computerSettingsSection: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Computer & VMs (Seam 2B)").font(.system(size: 20, weight: .semibold)).foregroundStyle(palette.ink)
      ForEach(ComputerEnvironmentDescriptor.allDescriptors) { desc in
        VStack(alignment: .leading, spacing: 4) {
          Text(desc.displayName).font(.subheadline.bold())
          Text(desc.summary).font(.caption).foregroundStyle(palette.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.panel, in: RoundedRectangle(cornerRadius: UIStyle.rowRadius))
      }
    }
  }

  private var voiceSettingsSection: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Voice & Shortcuts").font(.system(size: 20, weight: .semibold)).foregroundStyle(palette.ink)
      VStack(alignment: .leading, spacing: 8) {
        Text("• Global Quick Bar: ⌘E (works over any macOS app)")
        Text("• Stop Active Turn: ⌘.")
        Text("• Toggle Sidebar: ⌘\\")
        Text("• Speech-to-Text: 100% On-Device ($0 Apple Speech / local Metal transcribe model)")
        Text("• Text-to-Speech: Native macOS AVSpeechSynthesizer ($0)")
      }
      .font(.callout)
      .padding(14)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(palette.panel, in: RoundedRectangle(cornerRadius: UIStyle.panelRadius))
    }
  }
}

/// Complete Serein-style Updates card with full checking, handling, and install controls for Brok Bot.
public struct BrokUpdatesSettingsView: View {
  @Bindable public var updates: BrokUpdateManager
  public var activeTaskCount: Int
  public var palette: ThemePalette

  public init(updates: BrokUpdateManager, activeTaskCount: Int, palette: ThemePalette) {
    self.updates = updates
    self.activeTaskCount = activeTaskCount
    self.palette = palette
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text("Updates")
        .font(.system(size: 20, weight: .semibold))
        .foregroundStyle(palette.ink)

      VStack(alignment: .leading, spacing: 12) {
        HStack {
          VStack(alignment: .leading, spacing: 2) {
            Text("Brok Bot \(BrokUpdateManager.displayVersion)")
              .font(.headline)
            Text(statusSubtitle)
              .font(.caption)
              .foregroundStyle(palette.secondary)
          }
          Spacer()
          Button("Check Now") {
            Task { await updates.checkForUpdates(userInitiated: true) }
          }
          .disabled({
            if case .checking = updates.state { return true }
            if case .downloading = updates.state { return true }
            return false
          }())
        }

        if let pending = updates.state.pendingRelease {
          Divider()
          HStack(spacing: 12) {
            Image(systemName: "arrow.down.circle.fill")
              .foregroundStyle(palette.accent)
            VStack(alignment: .leading, spacing: 2) {
              Text(
                updates.state.isReadyToInstall
                  ? "Brok Bot \(pending.version.description) is ready to install"
                  : "Brok Bot \(pending.version.description) is available"
              )
              .font(.subheadline.bold())
              if !pending.releaseNotes.isEmpty {
                Text(pending.releaseNotes)
                  .font(.caption)
                  .foregroundStyle(palette.secondary)
                  .lineLimit(3)
              }
            }
            Spacer()
            Button("Skip") {
              updates.skipAvailableVersion()
            }
            Button(updates.state.isReadyToInstall ? "Install & Relaunch" : "Download & Install") {
              Task { await updates.installAndRelaunch(activeTaskCount: activeTaskCount) }
            }
            .buttonStyle(.borderedProminent)
          }
        }

        Divider()

        Toggle("Check for updates automatically", isOn: $updates.checksAutomatically)

        Picker("Check frequency", selection: $updates.checkFrequency) {
          ForEach(UpdateCheckFrequency.allCases) { freq in
            Text(freq.label).tag(freq)
          }
        }
        .disabled(!updates.checksAutomatically)

        Toggle("Download updates automatically", isOn: $updates.downloadsAutomatically)
          .disabled(!updates.checksAutomatically)

        Toggle("Install downloaded updates automatically on quit", isOn: $updates.installsAutomaticallyOnQuit)
          .disabled(!updates.checksAutomatically)

        Toggle("Include pre-release (beta) versions", isOn: $updates.includePrereleases)

        Divider()

        Text(
          "Brok Bot checks only sam-eer12/brok-bot GitHub Releases. Requests include no personal data or telemetry, and archives are SHA-256 verified when published."
        )
        .font(.caption)
        .foregroundStyle(palette.faint)
      }
      .padding(16)
      .background(palette.panel, in: RoundedRectangle(cornerRadius: UIStyle.panelRadius))
      .overlay(RoundedRectangle(cornerRadius: UIStyle.panelRadius).stroke(palette.hairline, lineWidth: 0.5))
    }
  }

  private var statusSubtitle: String {
    switch updates.state {
    case .idle:
      if let date = updates.lastCheckedAt {
        return "Last checked \(date.formatted(date: .abbreviated, time: .shortened))"
      }
      return "Ready to check sam-eer12/brok-bot releases"
    case .checking:
      return "Checking for updates…"
    case .upToDate:
      return "You’re up to date."
    case .available(let info):
      return "Version \(info.version.description) available"
    case .downloading(let info, _):
      return "Downloading Brok Bot \(info.version.description)…"
    case .readyToInstall(let info, _):
      return "Brok Bot \(info.version.description) downloaded and verified"
    case .failed(let msg):
      return "Update check failed: \(msg)"
    }
  }
}
