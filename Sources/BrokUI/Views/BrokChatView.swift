import BrokCore
import SwiftUI
import WebKit

/// Serein-inspired centered 768pt transcript + 26pt floating pill composer for Brok Bot.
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
        Rectangle().fill(palette.hairline).frame(height: 0.5)
        transcriptScroll
        approvalBanner
        errorBanner
        composerBar
          .padding(.horizontal, 16)
          .padding(.bottom, 14)
      }
      .frame(minWidth: 420)

      if showArtifactPane, let html = state.selectedArtifactHTML {
        VStack(spacing: 0) {
          HStack {
            Label("Sandboxed Artifact", systemImage: "shield.lefthalf.filled")
              .font(.system(size: 13, weight: .semibold))
              .foregroundStyle(palette.ink)
            Spacer()
            Button("Close") { showArtifactPane = false }
              .buttonStyle(.plain)
              .foregroundStyle(palette.secondary)
          }
          .padding(12)
          .background(palette.panel)
          Rectangle().fill(palette.hairline).frame(height: 0.5)
          SandboxedArtifactWebView(html: SandboxedArtifactHTML.wrap(bodyHTML: html, isDark: palette.isDark))
        }
        .frame(minWidth: 320, idealWidth: 420)
      }
    }
    .background(palette.background)
  }

  private var headerBar: some View {
    HStack(spacing: 10) {
      if state.sidebarCollapsed {
        Button {
          state.sidebarCollapsed = false
        } label: {
          Image(systemName: "sidebar.left")
            .foregroundStyle(palette.ink)
        }
        .buttonStyle(.plain)
      }

      BrokStageView(state: state.visualState, tint: .sky, size: 32)

      VStack(alignment: .leading, spacing: 1) {
        Text(activeAgentName)
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(palette.ink)
        Text(state.selectedModelID.isEmpty ? "No model connected (open Settings › Providers)" : state.selectedModelID)
          .font(.system(size: 11))
          .foregroundStyle(palette.faint)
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
      .frame(width: 96)

      if state.selectedArtifactHTML != nil {
        Button {
          showArtifactPane.toggle()
        } label: {
          Label("Artifact", systemImage: "sidebar.right")
        }
      }
    }
    .padding(.horizontal, 16)
    .frame(height: UIStyle.headerHeight)
    .background(palette.background)
  }

  private var activeAgentName: String {
    state.workspace.agents.first(where: { $0.id == state.selectedAgentID })?.name ?? "Brok"
  }

  private var transcriptScroll: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 14) {
        if state.messages.isEmpty && state.activeTurnID == nil {
          VStack(spacing: 12) {
            BrokStageView(state: .idle, tint: .sky, size: 60)
            Text("Ask Brok anything")
              .font(.system(size: 24, weight: .medium))
              .tracking(-0.4)
              .foregroundStyle(palette.ink)
            Text("Pure native Swift BYOK runtime · Local memory · Smart Trust approvals")
              .font(.system(size: 13))
              .foregroundStyle(palette.secondary)
          }
          .frame(maxWidth: .infinity)
          .padding(.top, 84)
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
                  .font(UIStyle.mono(11))
                  .foregroundStyle(palette.secondary)
                  .frame(maxWidth: .infinity, alignment: .leading)
              }
              .padding(10)
              .background(palette.panel, in: RoundedRectangle(cornerRadius: UIStyle.rowRadius))
            }

            if !state.streamingToolEvents.isEmpty {
              VStack(alignment: .leading, spacing: 4) {
                ForEach(state.streamingToolEvents, id: \.self) { tool in
                  Label(tool, systemImage: "wrench.and.screwdriver")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.secondary)
                }
              }
            }

            if !state.streamingAssistantText.isEmpty {
              Text(state.streamingAssistantText)
                .font(.system(size: 14))
                .lineSpacing(5)
                .textSelection(.enabled)
                .foregroundStyle(palette.ink)
                .padding(14)
                .background(palette.assistantBubble, in: RoundedRectangle(cornerRadius: UIStyle.bubbleRadius))
            }
          }
        }
      }
      .frame(maxWidth: UIStyle.composerWidth)
      .frame(maxWidth: .infinity)
      .padding(20)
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
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.ink)
              Text(req.summary)
                .font(.system(size: 12))
                .foregroundStyle(palette.secondary)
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
          .background(palette.raised, in: RoundedRectangle(cornerRadius: UIStyle.panelRadius))
          .overlay(
            RoundedRectangle(cornerRadius: UIStyle.panelRadius)
              .stroke(palette.warning.opacity(0.6), lineWidth: 1)
          )
        }
      }
      .frame(maxWidth: UIStyle.composerWidth)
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
          .font(.system(size: 12))
          .foregroundStyle(palette.ink)
        Spacer()
        Button("Dismiss") { state.lastError = nil }
          .font(.system(size: 12))
      }
      .padding(10)
      .background(palette.danger.opacity(0.14), in: RoundedRectangle(cornerRadius: UIStyle.rowRadius))
      .frame(maxWidth: UIStyle.composerWidth)
      .padding(.horizontal, 16)
      .padding(.bottom, 8)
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
          .foregroundStyle(state.voiceController.isListening ? palette.danger : palette.secondary)
          .frame(width: 28, height: 28)
      }
      .buttonStyle(.plain)
      .help("Local on-device voice dictation ($0)")

      TextField(
        state.activeTurnID == nil ? "Message Brok…" : "Steer active turn…",
        text: $draftInput,
        axis: .vertical
      )
      .textFieldStyle(.plain)
      .font(.system(size: 14))
      .lineLimit(1...5)
      .onSubmit { submitDraft() }

      if state.activeTurnID != nil {
        Button {
          Task { await state.stopActiveTurn() }
        } label: {
          Label("Stop", systemImage: "stop.fill")
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(palette.danger.opacity(0.2), in: Capsule())
            .foregroundStyle(palette.danger)
        }
        .buttonStyle(.plain)
        .keyboardShortcut(".", modifiers: .command)
      }

      Button {
        submitDraft()
      } label: {
        Image(systemName: "arrow.up.circle.fill")
          .font(.system(size: 24))
          .foregroundStyle(draftInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? palette.faint : palette.solid)
      }
      .buttonStyle(.plain)
      .disabled(draftInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
    .frame(maxWidth: UIStyle.composerWidth)
    .background(palette.pill, in: RoundedRectangle(cornerRadius: UIStyle.composerRadius))
    .overlay(
      RoundedRectangle(cornerRadius: UIStyle.composerRadius)
        .stroke(palette.edge, lineWidth: 0.75)
    )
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
      if message.role == .user { Spacer(minLength: 80) }

      VStack(alignment: .leading, spacing: 6) {
        if !message.thinking.isEmpty {
          DisclosureGroup("Thinking") {
            Text(message.thinking)
              .font(UIStyle.mono(11))
              .foregroundStyle(palette.secondary)
          }
          .font(.system(size: 12))
        }

        Text(message.content)
          .font(.system(size: 14))
          .lineSpacing(5)
          .textSelection(.enabled)
          .foregroundStyle(message.role == .user ? palette.onUserBubble : palette.ink)

        if message.role == .assistant {
          HStack(spacing: 8) {
            Button(action: onSpeak) {
              Label("Speak", systemImage: "speaker.wave.2")
                .font(.system(size: 11))
                .foregroundStyle(palette.secondary)
            }
            .buttonStyle(.plain)
          }
        }
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 10)
      .background(
        message.role == .user ? palette.userBubble : palette.assistantBubble,
        in: RoundedRectangle(cornerRadius: UIStyle.bubbleRadius)
      )
      .overlay(
        RoundedRectangle(cornerRadius: UIStyle.bubbleRadius)
          .stroke(palette.hairline, lineWidth: message.role == .user ? 0 : 0.5)
      )

      if message.role != .user { Spacer(minLength: 80) }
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
