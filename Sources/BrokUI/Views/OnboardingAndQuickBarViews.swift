import BrokCore
import SwiftUI

public struct OnboardingView: View {
  @Bindable public var state: BrokAppState
  @State private var step = 1
  @State private var providerID = "xai"
  @State private var apiKey = ""
  @State private var modelID = "grok-3"
  @State private var message: String?

  public init(state: BrokAppState) {
    self.state = state
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      HStack(spacing: 12) {
        BrokStageView(state: .idle, tint: .sky, size: 48)
        VStack(alignment: .leading, spacing: 2) {
          Text("Welcome to Brok Bot")
            .font(.title2.bold())
          Text("Step \(step) of 3 · Free & Open Source Native macOS Agent")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }

      Divider()

      if step == 1 {
        VStack(alignment: .leading, spacing: 12) {
          Text("1. Connect a BYOK Provider or Local Server")
            .font(.headline)
          Picker("Provider", selection: $providerID) {
            ForEach(ProviderTable.entries.prefix(12)) { entry in
              Text(entry.name).tag(entry.id)
            }
          }
          SecureField("Paste API Key (saved in macOS Keychain)", text: $apiKey)
          TextField("Default Model ID", text: $modelID)
          HStack {
            Button("Save BYOK Key") {
              guard let entry = ProviderTable.entry(id: providerID) else { return }
              Task {
                try? await state.addBYOKConnection(entry: entry, apiKey: apiKey, modelID: modelID)
                message = "Connected \(entry.name)!"
              }
            }
            Button("Auto-Detect Ollama / LM Studio") {
              Task { await state.detectLocalModelServers() }
            }
          }
          if let message { Text(message).font(.caption).foregroundStyle(.green) }
        }
      } else if step == 2 {
        VStack(alignment: .leading, spacing: 10) {
          Text("2. Optional macOS Capabilities")
            .font(.headline)
          Text("• Mail, Calendar, Reminders & iMessage bridges run locally on your Mac.")
          Text("• Smart Trust gates every external write with single-use action-bound confirmation.")
          Text("• Voice dictation & speech run 100% on-device ($0 API cost).")
        }
      } else {
        VStack(alignment: .leading, spacing: 12) {
          Text("3. Meet Brok")
            .font(.headline)
          Text("Press ⌘E anytime to summon the Quick Bar, or pick a starter prompt:")
          HStack {
            Button("Summarize my workspace") {
              state.showOnboarding = false
              Task { await state.sendMessage("Summarize what you can do in my workspace.") }
            }
            Button("Open Swarm Board") {
              state.showOnboarding = false
              state.selectedSection = .swarm
            }
          }
        }
      }

      Spacer()

      HStack {
        if step > 1 {
          Button("Back") { step -= 1 }
        }
        Spacer()
        if step < 3 {
          Button("Next") { step += 1 }
            .buttonStyle(.borderedProminent)
        } else {
          Button("Get Started") { state.showOnboarding = false }
            .buttonStyle(.borderedProminent)
        }
      }
    }
    .padding(24)
  }
}

public struct QuickBarView: View {
  @Bindable public var state: BrokAppState
  public var onDismiss: (() -> Void)?
  @State private var query = ""

  public init(state: BrokAppState, onDismiss: (() -> Void)? = nil) {
    self.state = state
    self.onDismiss = onDismiss
  }

  public var body: some View {
    HStack(spacing: 12) {
      BrokStageView(state: state.visualState, tint: .sky, size: 32)
      TextField("Ask Brok anything (⌘E)…", text: $query)
        .textFieldStyle(.plain)
        .font(.title3)
        .onSubmit {
          let text = query
          query = ""
          state.selectedSection = .chat
          onDismiss?()
          Task { await state.sendMessage(text) }
        }
      Button {
        Task { await state.voiceController.toggleListening() }
      } label: {
        Image(systemName: state.voiceController.isListening ? "mic.fill" : "mic")
      }
      .buttonStyle(.borderless)
    }
    .padding(16)
    .frame(minWidth: 520)
  }
}
