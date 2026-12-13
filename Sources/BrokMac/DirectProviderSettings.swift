import SwiftUI
import BrokKit

/// Brok Native's model providers (Settings › Engines & models): every BYOK connection runs in
/// Brok's own process, on the OpenAI-compatible or the native Anthropic wire. Keys live only in
/// Keychain; an API key never replaces an engine's own subscription.
struct DirectProviderSettings: View {
  @ObservedObject private var store = ProviderStore.shared
  @State private var connecting = false
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Brok Native · Model providers").font(AssistantType.name)
      Text("Paste a key from Anthropic, OpenAI, xAI Grok, Google Gemini, OpenRouter and 40 more, or use a local model through Ollama or LM Studio. Brok sends requests straight from this Mac.")
        .font(UIStyle.meta).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      ForEach(store.connections.connections) { connection in
        DirectConnectionRow(connection: connection, store: store)
      }
      HStack {
        Button("Connect a provider") { connecting = true }
        Button("Find local models") { Task { await store.probeLocal(connect: true) } }
          .help("Connects Ollama, LM Studio and other local servers running on this Mac")
      }
    }
    .sheet(isPresented: $connecting) { ProviderConnectSheet() }
  }
}

/// Pick a provider, then paste its key: the one flow Settings, onboarding and the chat's connect
/// card share.
struct ProviderConnectSheet: View {
  var preselected: ProviderEntry?
  var done: (ProviderConnection) -> Void = { _ in }
  @ObservedObject private var store = ProviderStore.shared
  @State private var connecting: ProviderEntry?
  var body: some View {
    VStack(alignment: .leading) {
      if let entry = connecting ?? preselected {
        ProviderConnectionForm(store: store, entry: entry, back: preselected == nil ? { connecting = nil } : nil, done: done)
      } else {
        ProviderDirectory(store: store) { connecting = $0 }
      }
    }
  }
}

/// Brok Native's row on the first-run connect page: what is connected, and the two ways to add
/// a model (a key, or a local server).
struct BrokNativeConnect: View {
  @ObservedObject private var store = ProviderStore.shared
  @State private var connecting = false
  @State private var preselected: ProviderEntry?
  @State private var finding = false
  @Environment(\.palette) private var p
  /// The providers most people already have a key for, one click each.
  static let quick = ["anthropic", "openai", "xai", "google", "openrouter"]

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if !store.enabled.isEmpty {
        Text("Connected: " + store.enabled.map(\.name).joined(separator: ", "))
          .font(UIStyle.meta).foregroundStyle(p.success).fixedSize(horizontal: false, vertical: true)
      }
      HStack(spacing: 6) {
        ForEach(Self.quick.compactMap { id in ProviderTable.entries.first { $0.id == id } }) { entry in
          Button(entry.name) {
            preselected = entry
            connecting = true
          }
          .buttonStyle(QuietButton())
        }
      }
      HStack(spacing: 8) {
        Button("Other providers…") {
          preselected = nil
          connecting = true
        }
        .buttonStyle(PrimaryButton())
        Button(finding ? "Looking…" : "Use a local model") {
          finding = true
          Task {
            await store.probeLocal(connect: true)
            finding = false
          }
        }
        .buttonStyle(QuietButton()).disabled(finding)
        .help("Connects Ollama, LM Studio, llama.cpp or vLLM running on this Mac")
      }
      Text("Keys are saved in your Mac's Keychain. Requests go straight from this Mac to the provider.")
        .font(UIStyle.micro).foregroundStyle(p.faint).fixedSize(horizontal: false, vertical: true)
    }
    .sheet(isPresented: $connecting) {
      ProviderConnectSheet(preselected: preselected) { _ in connecting = false }
    }
  }
}

private struct ProviderDirectory: View {
  @ObservedObject var store: ProviderStore
  let select: (ProviderEntry) -> Void
  @Environment(\.dismiss) private var dismiss
  @Environment(\.palette) private var p
  @State private var query = ""
  @State private var showMore = false

  var body: some View {
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let matches = ProviderTable.all(store.catalog).filter {
      term.isEmpty || $0.name.localizedCaseInsensitiveContains(term) || $0.id.localizedCaseInsensitiveContains(term)
    }
    let groups = Dictionary(grouping: matches, by: \.section)

    VStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 14) {
        HStack(spacing: 10) {
          BrokMark(size: 19).frame(width: 34, height: 34)
            .background(p.track, in: RoundedRectangle(cornerRadius: UIStyle.rowRadius))
            .accessibilityHidden(true)
          Text("Connect a provider").role(.title).foregroundStyle(p.ink)
            .accessibilityAddTraits(.isHeader)
          Spacer()
          Button("Done") { dismiss() }
            .buttonStyle(QuietButton(bordered: true)).keyboardShortcut(.cancelAction)
        }
        ChatSearchField(query: $query, prompt: "Search providers")
          .overlay(Capsule().strokeBorder(p.line, lineWidth: UIStyle.hairline).allowsHitTesting(false))
      }
      .padding(.horizontal, 22).padding(.top, 18).padding(.bottom, 14)

      Rectangle().fill(p.line).frame(height: UIStyle.hairline)

      if matches.isEmpty {
        Text("No matching providers").role(.meta)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 16) {
            ForEach(ProviderSection.allCases, id: \.self) { section in
              if let rows = groups[section] {
                group(section, rows: rows, searching: !term.isEmpty)
              }
            }
          }
          .padding(.horizontal, 22).padding(.vertical, 14)
        }
      }
    }
    .frame(width: UIStyle.wide(480), height: 520)
    .background(p.background)
    .task { await store.probeLocal(connect: false) }
  }

  private func group(_ section: ProviderSection, rows: [ProviderEntry], searching: Bool) -> some View {
    let shape = RoundedRectangle(cornerRadius: UIStyle.panelRadius)
    let canCollapse = section == .more && !searching
    return VStack(alignment: .leading, spacing: 6) {
      if !canCollapse {
        Text(section.pickerTitle).font(UIStyle.metaStrong).foregroundStyle(p.secondary)
          .padding(.leading, 4).accessibilityAddTraits(.isHeader)
      }
      LazyVStack(spacing: 0) {
        if canCollapse {
          Button { showMore.toggle() } label: {
            HStack {
              Text(section.pickerTitle).font(UIStyle.bodyStrong).foregroundStyle(p.ink)
              Spacer()
              InterfaceIcon(systemName: showMore ? "chevron.up" : "chevron.down", size: 12)
                .foregroundStyle(p.secondary).accessibilityHidden(true)
            }
            .padding(.horizontal, 10).frame(minHeight: 40)
            .hoverWash(in: RoundedRectangle(cornerRadius: UIStyle.rowRadius))
            .keyboardFocusRing(RoundedRectangle(cornerRadius: UIStyle.rowRadius))
          }
          .buttonStyle(.pressable).accessibilityValue(showMore ? "Expanded" : "Collapsed")
        }
        if !canCollapse || showMore {
          ForEach(rows) { row in
            if canCollapse || row.id != rows.first?.id {
              Rectangle().fill(p.line).frame(height: UIStyle.hairline).padding(.horizontal, 8)
            }
            providerRow(row)
          }
        }
      }
      .padding(5)
      .background(p.card, in: shape)
      .overlay(shape.strokeBorder(p.line, lineWidth: UIStyle.hairline).allowsHitTesting(false))
    }
  }

  private func providerRow(_ row: ProviderEntry) -> some View {
    let shape = RoundedRectangle(cornerRadius: UIStyle.rowRadius)
    let running = store.running.contains(row.id)
    return Button { select(row) } label: {
      HStack(spacing: 10) {
        providerMark(row)
        Text(row.name).font(UIStyle.bodyStrong).foregroundStyle(p.ink)
        Spacer(minLength: 8)
        if store.connection(row.id) != nil {
          Label {
            Text("Connected")
          } icon: {
            InterfaceIcon(systemName: "checkmark", size: 10)
          }
          .font(UIStyle.meta).foregroundStyle(p.success)
        }
        if row.localPort != nil {
          Text(running ? "Running" : "Not running").font(UIStyle.meta)
            .foregroundStyle(running ? p.success : p.secondary)
        } else if row.wire == .anthropicMessages && row.id != "anthropic" {
          Text("Anthropic API").role(.meta)
        } else if row.wire == .openaiResponses {
          Text("Responses API").role(.meta)
        }
        InterfaceIcon(systemName: "chevron.right", size: 11)
          .foregroundStyle(p.faint).accessibilityHidden(true)
      }
      .padding(.horizontal, 10).padding(.vertical, 5).frame(minHeight: 40)
      .hoverWash(in: shape)
      .keyboardFocusRing(shape)
    }
    .buttonStyle(.pressable)
    .accessibilityElement(children: .combine)
  }

  @ViewBuilder private func providerMark(_ row: ProviderEntry) -> some View {
    let symbols = ["anthropic": "brand.claude", "openai": "brand.codex", "xai": "harness.grok"]
    if let symbol = symbols[row.id] ?? (row.localPort == nil ? nil : "desktopcomputer") {
      InterfaceIcon(systemName: symbol, size: 14).foregroundStyle(p.ink)
        .frame(width: 26, height: 26)
        .background(p.track, in: RoundedRectangle(cornerRadius: UIStyle.controlRadius))
        .accessibilityHidden(true)
    } else {
      AppLogoTile(id: row.id == "google" ? "gemini" : row.id, name: row.name, size: 26)
    }
  }
}

private extension ProviderSection {
  var pickerTitle: String {
    switch self {
    case .major: return "Major providers"
    case .open: return "Open model providers"
    case .fast: return "Fast inference"
    case .router: return "Model gateways"
    case .enterprise: return "Enterprise"
    case .local: return "Local models"
    case .custom: return "Custom connections"
    case .more: return "Additional providers"
    }
  }
}

private struct DirectConnectionRow: View {
  let connection: ProviderConnection
  @ObservedObject var store: ProviderStore
  @State private var model = ""
  @State private var status = ""
  @State private var checking = false
  @State private var confirmingRemoval = false
  /// The API a connection's turns use, in the words its row shows.
  static func wireCaption(_ wire: ProviderWire) -> String {
    switch wire {
    case .openaiChat: return "OpenAI-compatible API"
    case .openaiResponses: return "OpenAI Responses API"
    case .anthropicMessages: return "Anthropic Messages API"
    }
  }
  var body: some View {
    VStack(alignment: .leading) {
      Toggle(connection.name, isOn: Binding(get: { connection.enabled }, set: { value in
        do { try store.setEnabled(connection.id, value); status = "" }
        catch { status = error.localizedDescription }
      })).font(.headline)
      Text(Self.wireCaption(connection.wire) + " · in-process")
        .font(.caption).foregroundStyle(.secondary)
      if connection.enabled, let first = connection.models.first {
        let selected = connection.models.contains(model) ? model : first
        HStack {
          SettingsPopUp(
            "Model",
            selection: Binding(get: { selected }, set: { model = $0; status = "" }),
            choices: connection.models.map { SettingsChoice(value: $0, label: $0) }
          )
          Button(checking ? "Testing…" : "Test model") {
            checking = true
            Task { @MainActor in
              defer { checking = false }
              do { try await store.testDirectHTTP(connection, model: selected); status = selected + " answered." }
              catch { status = error.localizedDescription }
            }
          }.help("Sends a short request using this connection.")
        }
      }
      HStack {
        Button("Refresh models") {
          checking = true
          Task { @MainActor in
            defer { checking = false }
            do { try await store.refreshModels(connection); status = "Model list refreshed." }
            catch { status = error.localizedDescription }
          }
        }
        Button("Remove connection", role: .destructive) { confirmingRemoval = true }
      }
      .brokConfirm(
        "Remove " + connection.name + " and its saved key?",
        isPresented: $confirmingRemoval,
        confirmTitle: "Remove connection",
        destructive: true
      ) {
        do { try store.remove(connection.id) } catch { status = error.localizedDescription }
      }
      if !status.isEmpty { Text(status).font(.caption) }
    }.disabled(checking)
  }
}

private struct ProviderConnectionForm: View {
  @ObservedObject var store: ProviderStore
  @Environment(\.dismiss) private var dismiss
  let entry: ProviderEntry
  var back: (() -> Void)?
  var done: (ProviderConnection) -> Void = { _ in }
  @State private var fields: [ProviderField: String] = [:]
  @State private var secret = ""
  @State private var modelID = ""
  @State private var busy = false
  @State private var error = ""
  private var needsModelID: Bool { !entry.lists && store.catalog.modelIDs(entry.catalogID).isEmpty }
  var body: some View {
    Form {
        Text(entry.name).font(.headline)
        if let link = entry.keyPage.flatMap(URL.init(string:)) { Link("Get a key", destination: link) }
        ForEach(entry.fields, id: \.self) { field in
          TextField(field == .baseURL ? "Base URL" : field.rawValue.capitalized,
            text: Binding(get: { fields[field] ?? "" }, set: { fields[field] = $0 }))
        }
        if !entry.keyless { SecureField("API key", text: $secret) }
        // A provider with no model list of its own and none in the catalog needs one named; a
        // deployment name (Azure) is a model ID too.
        TextField(needsModelID ? "Model ID" : "Model ID (optional)", text: $modelID)
        if let note = entry.note { Text(note).font(.caption) }
        if !error.isEmpty { Text(error).foregroundStyle(.secondary) }
        HStack {
          if let back { Button("Back", action: back) }
          Button("Cancel") { dismiss() }
          Button(busy ? "Connecting…" : "Connect") {
            busy = true
            Task { @MainActor in
              defer { busy = false }
              do {
                let connection = try await store.connect(entry, fields: fields, key: secret, directHTTP: true, modelID: modelID)
                secret = ""
                done(connection)
                dismiss()
              } catch { self.error = error.localizedDescription }
            }
          }.keyboardShortcut(.defaultAction)
        }
    }.disabled(busy).padding(24).frame(width: 420)
  }
}
