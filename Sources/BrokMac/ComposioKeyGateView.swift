import AppKit
import BrokKit
import SwiftUI

// MARK: - First-time Composio API key gate

/// Shown when entering Marketplace › Apps with no Composio API key connected: asks for the
/// person's Composio Project API key, tests it live against Composio, saves it to Keychain,
/// and loads the full Composio catalog into the Marketplace.
struct ComposioKeyGateView: View {
  let onSkip: () -> Void
  let onAddCustom: () -> Void
  let onOpenYours: () -> Void
  @ObservedObject private var composio = ComposioApps.shared
  @Environment(\.palette) private var p
  @State private var apiKey = ""
  @State private var testing = false
  @State private var statusText: String?
  @State private var errorText: String?
  @State private var consumerKeyCandidate: String?
  @State private var connectingConsumerMCP = false

  private var trimmedKey: String {
    apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 22) {
      HStack(spacing: 14) {
        AppLogoTile(id: "composio", name: "Composio", size: 48)
        VStack(alignment: .leading, spacing: 3) {
          Text("Composio Marketplace")
            .font(UIStyle.title)
            .foregroundStyle(p.ink)
            .accessibilityAddTraits(.isHeader)
          Text("Connect your Composio API key to browse the full app catalog by section, search apps, and connect accounts directly from Brok.")
            .font(AssistantType.body)
            .foregroundStyle(p.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }

      VStack(alignment: .leading, spacing: 0) {
        VStack(alignment: .leading, spacing: 10) {
          Text("1. Copy your Composio Project API key")
            .font(UIStyle.bodyStrong)
            .foregroundStyle(p.ink)
          VStack(alignment: .leading, spacing: 4) {
            Text("Open platform.composio.dev and sign in to your workspace.")
              .font(UIStyle.meta).foregroundStyle(p.secondary)
            Text("Go to Settings › API Keys, create or copy a Project API key (usually starts with ak_).")
              .font(UIStyle.meta).foregroundStyle(p.secondary)
            Text("Paste it below. Brok tests the key live, keeps it only in this Mac's Keychain, and loads your catalog.")
              .font(UIStyle.meta).foregroundStyle(p.secondary)
          }
          HStack(spacing: 8) {
            Button {
              if let url = URL(string: "https://platform.composio.dev/settings") {
                NSWorkspace.shared.open(url)
              }
            } label: {
              Label("Open platform.composio.dev", systemImage: "arrow.up.right")
            }
            .buttonStyle(QuietButton())
            .help("https://platform.composio.dev/settings")
          }
          .padding(.top, 2)
        }
        .padding(16)

        Rectangle().fill(p.hairline).frame(height: 0.5)

        VStack(alignment: .leading, spacing: 10) {
          Text("2. Test & connect your key")
            .font(UIStyle.bodyStrong)
            .foregroundStyle(p.ink)
          HStack(spacing: 8) {
            SecureField("Paste your Composio Project API key (ak_…)", text: $apiKey)
              .textFieldStyle(.brok)
              .onSubmit(testAndConnect)
              .disabled(testing || connectingConsumerMCP)
              .accessibilityLabel("Composio Project API key")
            Button(testing ? "Testing…" : "Test & Connect", action: testAndConnect)
              .buttonStyle(PrimaryButton())
              .disabled(trimmedKey.isEmpty || testing || connectingConsumerMCP)
          }

          if testing || connectingConsumerMCP, let statusText {
            HStack(spacing: 8) {
              ProgressView().controlSize(.small)
              Text(statusText)
                .font(UIStyle.meta)
                .foregroundStyle(p.secondary)
            }
          }

          if let errorText {
            VStack(alignment: .leading, spacing: 8) {
              Text(errorText)
                .font(UIStyle.meta)
                .foregroundStyle(p.danger)
                .fixedSize(horizontal: false, vertical: true)
              if let ck = consumerKeyCandidate {
                Button("Connect ck_… via Composio MCP instead") {
                  connectConsumerMCP(ck)
                }
                .buttonStyle(QuietButton())
                .disabled(connectingConsumerMCP)
              }
            }
          }
        }
        .padding(16)

        Rectangle().fill(p.hairline).frame(height: 0.5)

        VStack(alignment: .leading, spacing: 4) {
          Text(ConnectedApps.setupText)
            .role(.meta)
            .fixedSize(horizontal: false, vertical: true)
          Text(ConnectedApps.privacyText)
            .role(.meta)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .settingsCard()

      HStack(spacing: 10) {
        Button("Skip for now — browse built-in apps", action: onSkip)
          .buttonStyle(QuietButton())
        Button {
          onAddCustom()
        } label: {
          Label("Add custom MCP", systemImage: "plus")
        }
        .buttonStyle(QuietButton())
      }
    }
    .frame(maxWidth: 680, alignment: .leading)
    .onDisappear { apiKey = "" }
  }

  private func testAndConnect() {
    let candidate = trimmedKey
    guard !candidate.isEmpty, !testing else { return }
    errorText = nil
    consumerKeyCandidate = nil

    if candidate.hasPrefix("ck_") {
      consumerKeyCandidate = candidate
      errorText = "That looks like a Composio Consumer MCP key (ck_…). To browse the full Composio Marketplace catalog and connect apps directly in Brok, paste a Project API key (ak_…) from platform.composio.dev › Settings › API Keys."
      return
    }

    testing = true
    statusText = "Testing your Composio key…"
    Task { @MainActor in
      defer { testing = false }
      do {
        try await composio.turnOn(key: candidate)
        apiKey = ""
        statusText = "Key verified. Loading Composio catalog…"
        try? await composio.refreshToolkits()
        statusText = nil
      } catch {
        statusText = nil
        errorText = "Key test failed: \(error.localizedDescription)"
      }
    }
  }

  private func connectConsumerMCP(_ key: String) {
    guard let connector = ConnectorCatalog.byID("composio"), !connectingConsumerMCP else { return }
    connectingConsumerMCP = true
    statusText = "Connecting Composio Consumer MCP…"
    errorText = nil
    Task { @MainActor in
      defer { connectingConsumerMCP = false }
      do {
        try await OneClickConnect.shared.connectKey(connector, key: key)
        apiKey = ""
        consumerKeyCandidate = nil
        statusText = nil
        onOpenYours()
      } catch {
        statusText = nil
        errorText = "Consumer MCP connection failed: \(error.localizedDescription)"
      }
    }
  }
}
