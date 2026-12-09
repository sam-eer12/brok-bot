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
  @State private var query = ""
  @State private var showMore = false
  var body: some View {
    let entries = ProviderTable.all(store.catalog)
    VStack(alignment: .leading, spacing: 12) {
      Text("Connect a provider").font(.headline)
      TextField("Search providers", text: $query)
      List {
        ForEach(ProviderSection.allCases, id: \.self) { section in
          let rows = entries.filter { $0.section == section && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.id.localizedCaseInsensitiveContains(query)) }
          if !rows.isEmpty {
            Section(section.rawValue.capitalized) {
              if section == .more && query.isEmpty { Toggle("Show additional providers", isOn: $showMore) }
              if section != .more || showMore || !query.isEmpty {
                ForEach(rows) { row in
                  Button { select(row) } label: {
                    HStack {
                      Text(row.name)
                      if row.wire == .anthropic { Text("Anthropic API").font(.caption).foregroundStyle(.secondary) }
                      Spacer()
                      if store.connection(row.id) != nil { Text("Connected") }
                      if row.localPort != nil { Text(store.running.contains(row.id) ? "Running" : "Not running") }
                    }
                  }.buttonStyle(.plain)
                }
              }
            }
          }
        }
      }
      Button("Done") { dismiss() }
    }.padding().frame(width: 480, height: 520)
      .task { await store.probeLocal(connect: false) }
  }
}

private struct DirectConnectionRow: View {
  let connection: ProviderConnection
  @ObservedObject var store: ProviderStore
  @State private var model = ""
  @State private var status = ""
  @State private var checking = false
  @State private var confirmingRemoval = false
  var body: some View {
    VStack(alignment: .leading) {
      Toggle(connection.name, isOn: Binding(get: { connection.enabled }, set: { value in
        do { try store.setEnabled(connection.id, value); status = "" }
        catch { status = error.localizedDescription }
      })).font(.headline)
      Text(connection.wire == .anthropic ? "Anthropic Messages API · in-process" : "OpenAI-compatible API · in-process")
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
  var body: some View {
    Form {
        Text(entry.name).font(.headline)
        if let link = entry.keyPage.flatMap(URL.init(string:)) { Link("Get a key", destination: link) }
        ForEach(entry.fields, id: \.self) { field in
          TextField(field == .baseURL ? "Base URL" : field.rawValue.capitalized,
            text: Binding(get: { fields[field] ?? "" }, set: { fields[field] = $0 }))
        }
        if !entry.keyless { SecureField("API key", text: $secret) }
        TextField("Model ID (optional)", text: $modelID)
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
