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
              .font(.title.bold())
              .foregroundStyle(palette.inkPrimary)
            Text("\(state.workspace.agents.count) agents · \(state.workspace.schedules.count) schedules · \(state.pendingApprovals.count) needs you")
              .font(.callout)
              .foregroundStyle(palette.inkSecondary)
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
              .background(palette.card)
              .clipShape(RoundedRectangle(cornerRadius: 8))
            }
          }
        }

        VStack(alignment: .leading, spacing: 8) {
          Text("Quick Actions")
            .font(.headline)
            .foregroundStyle(palette.inkPrimary)
          HStack(spacing: 10) {
            Button("Open Brok Chat") { state.selectedSection = .chat }
            Button("Swarm Board") { state.selectedSection = .swarm }
            Button("Setup Onboarding") { state.showOnboarding = true }
          }
        }
      }
      .padding(20)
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
          .font(.title2.bold())
          .foregroundStyle(palette.inkPrimary)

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
        .background(palette.card)
        .clipShape(RoundedRectangle(cornerRadius: 10))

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
                .foregroundStyle(palette.inkSecondary)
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
          .background(palette.card)
          .clipShape(RoundedRectangle(cornerRadius: 8))
        }
      }
      .padding(20)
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
          .font(.title2.bold())
          .foregroundStyle(palette.inkPrimary)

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
                .foregroundStyle(palette.inkSecondary)
            }
            Spacer()
            Button("Archive") {
              Task { await state.archiveMemory(id: entry.id) }
            }
          }
          .padding(12)
          .background(palette.card)
          .clipShape(RoundedRectangle(cornerRadius: 8))
        }

        Text("Bundled & Learned Skills (\(state.bundledSkills.count + state.learnedSkills.count))")
          .font(.headline)
        ForEach(state.bundledSkills) { skill in
          VStack(alignment: .leading, spacing: 4) {
            Text(skill.name).font(.subheadline.bold())
            Text(skill.description).font(.caption).foregroundStyle(palette.inkSecondary)
          }
          .padding(10)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(palette.card)
          .clipShape(RoundedRectangle(cornerRadius: 8))
        }
      }
      .padding(20)
    }
  }
}

public struct AppsAndVaultView: View {
  @Bindable public var state: BrokAppState
  public var palette: ThemePalette

  @State private var selectedProviderID = "anthropic"
  @State private var apiKeyInput = ""
  @State private var modelIDInput = "claude-sonnet-4-20250514"
  @State private var statusMessage: String?

  public init(state: BrokAppState, palette: ThemePalette) {
    self.state = state
    self.palette = palette
  }

  public var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        Text("BYOK Providers, CLI Harnesses & Vault")
          .font(.title2.bold())
          .foregroundStyle(palette.inkPrimary)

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
          if let statusMessage {
            Text(statusMessage).font(.caption).foregroundStyle(palette.accent)
          }
        }
        .padding(14)
        .background(palette.card)
        .clipShape(RoundedRectangle(cornerRadius: 10))

        VStack(alignment: .leading, spacing: 8) {
          Text("Coding Harnesses (ACP)").font(.headline)
          Text("Antigravity CLI (agy): \(state.antigravityBinaryPath ?? "Not detected")")
            .font(.callout)
          Text("OpenCode CLI (opencode): \(state.openCodeBinaryPath ?? "Not detected")")
            .font(.callout)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.card)
        .clipShape(RoundedRectangle(cornerRadius: 10))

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
          .background(palette.card)
          .clipShape(RoundedRectangle(cornerRadius: 10))
        }
      }
      .padding(20)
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
          .font(.title2.bold())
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
    .padding(20)
  }

  private func statCard(_ title: String, value: String) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(title).font(.caption).foregroundStyle(palette.inkSecondary)
      Text(value).font(.title3.bold()).foregroundStyle(palette.inkPrimary)
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(palette.card)
    .clipShape(RoundedRectangle(cornerRadius: 10))
  }
}

public struct SettingsView: View {
  @Bindable public var state: BrokAppState
  public var palette: ThemePalette

  public init(state: BrokAppState, palette: ThemePalette) {
    self.state = state
    self.palette = palette
  }

  public var body: some View {
    Form {
      Picker("Appearance", selection: $state.appearancePreference) {
        ForEach(AppearancePreference.allCases) { pref in
          Text(pref.label).tag(pref)
        }
      }
      .pickerStyle(.segmented)

      Section("Runtime Seam") {
        LabeledContent("Backend Mode", value: {
          switch state.runtime.kind {
          case .localMac: return "Local In-Process Swift"
          case .remoteCloud(let url): return "Remote Cloud (\(url.host ?? url.absoluteString))"
          }
        }())
      }

      Section("Compute Environments (Seam 2B)") {
        ForEach(ComputerEnvironmentDescriptor.allDescriptors) { desc in
          VStack(alignment: .leading, spacing: 2) {
            Text(desc.displayName).font(.subheadline.bold())
            Text(desc.summary).font(.caption).foregroundStyle(palette.inkSecondary)
          }
        }
      }
    }
    .formStyle(.grouped)
  }
}
