import BrokCore
import SwiftUI
import WebKit

public struct BrokChatView: View {
  @Bindable public var state: BrokAppState
  public var palette: ThemePalette

  @State private var draftInput: String = ""
  @State private var showArtifactPane: Bool = false

  public init(state: BrokAppState, palette: ThemePalette) {
    self.state = state
    self.palette = palette
  }

  public var body: some View {
    HSplitView {
      VStack(spacing: 0) {
        headerBar
        Divider().overlay(palette.border)
        transcriptScroll
        approvalBanner
        errorBanner
        Divider().overlay(palette.border)
        composerBar
      }
      .frame(minWidth: 420)

      if showArtifactPane, let html = state.selectedArtifactHTML {
        VStack(spacing: 0) {
          HStack {
            Label("Sandboxed Artifact", systemImage: "shield.lefthalf.filled")
              .font(.headline)
            Spacer()
            Button("Close") { showArtifactPane = false }
          }
          .padding(12)
          .background(palette.sidebar)
          Divider().overlay(palette.border)
          SandboxedArtifactWebView(html: SandboxedArtifactHTML.wrap(bodyHTML: html, isDark: palette.isDark))
        }
        .frame(minWidth: 320, idealWidth: 420)
      }
    }
    .background(palette.canvas)
  }

  private var headerBar: some View {
    HStack(spacing: 12) {
      BrokStageView(state: state.visualState, tint: .sky, size: 36)

      VStack(alignment: .leading, spacing: 2) {
        Text(activeAgentName)
          .font(.headline)
          .foregroundStyle(palette.inkPrimary)
        Text(state.selectedModelID.isEmpty ? "No model selected (connect in Apps & Vault)" : state.selectedModelID)
          .font(.caption)
          .foregroundStyle(palette.inkSecondary)
      }

      Spacer()

      Picker("Engine", selection: $state.selectedEngine) {
        Text("Brok Native").tag(AgentEngineKind.brokNativeBYOK)
        Text("OpenCode ACP").tag(AgentEngineKind.openCodeACP)
        Text("Antigravity ACP").tag(AgentEngineKind.antigravityACP)
      }
      .labelsHidden()
      .frame(width: 145)

      Picker("Effort", selection: $state.selectedEffort) {
        ForEach(ModelEffort.allCases, id: \.self) { effort in
          Text(effort.rawValue.capitalized).tag(effort)
        }
      }
      .labelsHidden()
      .frame(width: 100)

      if state.selectedArtifactHTML != nil {
        Button {
          showArtifactPane.toggle()
        } label: {
          Label("Artifact", systemImage: "sidebar.right")
        }
      }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
    .background(palette.sidebar)
  }

  private var activeAgentName: String {
    state.workspace.agents.first(where: { $0.id == state.selectedAgentID })?.name ?? "Brok"
  }

  private var transcriptScroll: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 14) {
        if state.messages.isEmpty && state.activeTurnID == nil {
          VStack(spacing: 12) {
            BrokStageView(state: .idle, tint: .sky, size: 64)
            Text("Ask Brok anything")
              .font(.title3.weight(.semibold))
              .foregroundStyle(palette.inkPrimary)
            Text("Pure native Swift BYOK runtime · Local memory · Smart Trust approvals")
              .font(.callout)
              .foregroundStyle(palette.inkSecondary)
          }
          .frame(maxWidth: .infinity)
          .padding(.top, 72)
        }

        ForEach(state.messages) { msg in
          MessageRowView(message: msg, palette: palette) {
            state.voiceController.speak(msg.content)
          }
        }

        if state.activeTurnID != nil {
          VStack(alignment: .leading, spacing: 8) {
            if !state.streamingThinkingText.isEmpty {
              DisclosureGroup("Thinking Trail") {
                Text(state.streamingThinkingText)
                  .font(.caption.monospaced())
                  .foregroundStyle(palette.inkSecondary)
                  .frame(maxWidth: .infinity, alignment: .leading)
              }
              .padding(10)
              .background(palette.card)
              .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            if !state.streamingToolEvents.isEmpty {
              VStack(alignment: .leading, spacing: 4) {
                ForEach(state.streamingToolEvents, id: \.self) { tool in
                  Label(tool, systemImage: "wrench.and.screwdriver")
                    .font(.caption)
                    .foregroundStyle(palette.inkSecondary)
                }
              }
            }

            if !state.streamingAssistantText.isEmpty {
              Text(state.streamingAssistantText)
                .textSelection(.enabled)
                .foregroundStyle(palette.inkPrimary)
                .padding(12)
                .background(palette.card)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
          }
        }
      }
      .padding(16)
    }
  }

  @ViewBuilder
  private var approvalBanner: some View {
    if !state.pendingApprovals.isEmpty {
      VStack(spacing: 8) {
        ForEach(state.pendingApprovals, id: \.approvalID) { req in
          HStack(spacing: 12) {
            Image(systemName: "exclamationmark.shield.fill")
              .foregroundStyle(palette.warning)
            VStack(alignment: .leading, spacing: 2) {
              Text("Smart Trust Approval: \(req.toolName)")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.inkPrimary)
              Text(req.summary)
                .font(.caption)
                .foregroundStyle(palette.inkSecondary)
            }
            Spacer()
            Button("Deny") {
              Task { await state.resolveApproval(id: req.approvalID, decision: .deny(reason: "Declined in UI")) }
            }
            Button("Approve Once") {
              Task { await state.resolveApproval(id: req.approvalID, decision: .approveOnce) }
            }
            .buttonStyle(.borderedProminent)
          }
          .padding(12)
          .background(palette.elevatedCard)
          .overlay(RoundedRectangle(cornerRadius: 10).stroke(palette.warning.opacity(0.6), lineWidth: 1))
          .clipShape(RoundedRectangle(cornerRadius: 10))
        }
      }
      .padding(.horizontal, 16)
      .padding(.bottom, 8)
    }
  }

  @ViewBuilder
  private var errorBanner: some View {
    if let err = state.lastError {
      HStack {
        Image(systemName: "xmark.octagon.fill")
          .foregroundStyle(palette.danger)
        Text(err)
          .font(.caption)
          .foregroundStyle(palette.inkPrimary)
        Spacer()
        Button("Dismiss") { state.lastError = nil }
          .font(.caption)
      }
      .padding(10)
      .background(palette.danger.opacity(0.14))
      .padding(.horizontal, 16)
    }
  }

  private var composerBar: some View {
    HStack(spacing: 10) {
      Button {
        Task {
          await state.voiceController.toggleListening()
          if !state.voiceController.isListening && !state.voiceController.liveTranscript.isEmpty {
            draftInput = state.voiceController.liveTranscript
          }
        }
      } label: {
        Image(systemName: state.voiceController.isListening ? "mic.fill" : "mic")
          .foregroundStyle(state.voiceController.isListening ? palette.danger : palette.inkSecondary)
      }
      .buttonStyle(.borderless)
      .help("Local voice dictation ($0 on-device)")

      TextField(
        state.activeTurnID == nil ? "Message Brok…" : "Steer active turn…",
        text: $draftInput,
        axis: .vertical
      )
      .textFieldStyle(.plain)
      .lineLimit(1...5)
      .onSubmit { submitDraft() }

      if state.activeTurnID != nil {
        Button {
          Task { await state.stopActiveTurn() }
        } label: {
          Label("Stop", systemImage: "stop.fill")
        }
        .tint(palette.danger)
        .keyboardShortcut(".", modifiers: .command)
      }

      Button {
        submitDraft()
      } label: {
        Image(systemName: "arrow.up.circle.fill")
          .font(.title2)
      }
      .buttonStyle(.borderless)
      .disabled(draftInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    .padding(12)
    .background(palette.sidebar)
  }

  private func submitDraft() {
    let text = draftInput
    draftInput = ""
    Task { await state.sendMessage(text) }
  }
}

private struct MessageRowView: View {
  let message: ChatMessageItem
  let palette: ThemePalette
  let onSpeak: () -> Void

  var body: some View {
    HStack(alignment: .top) {
      if message.role == .user { Spacer(minLength: 60) }

      VStack(alignment: .leading, spacing: 6) {
        if !message.thinking.isEmpty {
          DisclosureGroup("Thinking") {
            Text(message.thinking)
              .font(.caption.monospaced())
              .foregroundStyle(palette.inkSecondary)
          }
          .font(.caption)
        }

        Text(message.content)
          .textSelection(.enabled)
          .foregroundStyle(palette.inkPrimary)

        if message.role == .assistant {
          HStack(spacing: 8) {
            Button(action: onSpeak) {
              Label("Speak", systemImage: "speaker.wave.2")
                .font(.caption2)
            }
            .buttonStyle(.borderless)
          }
        }
      }
      .padding(12)
      .background(message.role == .user ? palette.accent.opacity(0.18) : palette.card)
      .overlay(RoundedRectangle(cornerRadius: 10).stroke(palette.border, lineWidth: 1))
      .clipShape(RoundedRectangle(cornerRadius: 10))

      if message.role != .user { Spacer(minLength: 60) }
    }
  }
}

public struct SandboxedArtifactWebView: NSViewRepresentable {
  public var html: String

  public init(html: String) {
    self.html = html
  }

  public func makeNSView(context: Context) -> WKWebView {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    let webView = WKWebView(frame: .zero, configuration: config)
    webView.loadHTMLString(html, baseURL: nil)
    return webView
  }

  public func updateNSView(_ webView: WKWebView, context: Context) {
    webView.loadHTMLString(html, baseURL: nil)
  }
}
