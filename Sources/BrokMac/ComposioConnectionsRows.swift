import BrokKit
import SwiftUI

/// Online apps (Composio), one card: Composio's row (paste a key; then Refresh and Turn off in its
/// ⋯ menu), a row per connected app with its logo and Disconnect…, chips with each suggested app's
/// logo that open Composio's hosted sign-in in the default browser, what Brok may do with them,
/// the scheduled-tasks switch and the blocked tools. Off until a key answers.
struct ComposioConnectionsRows: View {
  @ObservedObject private var apps = ComposioApps.shared
  @ObservedObject private var plugins = PluginHost.shared
  @Environment(\.palette) private var p
  @State private var key = ""
  @State private var search = ""
  @State private var remoteMatches: [ConnectedApps.Toolkit] = []
  @State private var searchingRemote = false
  @State private var browseAll = false
  @State private var status: String?
  @State private var busy = false
  @State private var changes = ComposioApps.changesAllowed
  @State private var unattended = ComposioApps.unattendedAllowed
  @State private var blocked = ComposioApps.blocked
  @State private var blockDraft = ""
  @State private var leaving: ConnectedApps.Account?

  /// Suggested apps not connected yet, offered as quick-connect chips.
  private var offered: [(slug: String, name: String)] {
    ConnectedApps.suggested.filter { app in !apps.accounts.contains { $0.app == app.slug } }
  }

  private var trimmedSearch: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

  /// Live matches across the full Composio toolkit catalog (plus remote search results).
  private var catalogMatches: [ConnectedApps.Toolkit] {
    var bySlug: [String: ConnectedApps.Toolkit] = [:]
    let source = trimmedSearch.isEmpty ? apps.toolkits : apps.toolkits.filter { $0.matches(trimmedSearch) }
    for item in source { bySlug[item.slug] = item }
    if !trimmedSearch.isEmpty {
      for item in remoteMatches where item.matches(trimmedSearch) { bySlug[item.slug] = item }
    }
    return bySlug.values.sorted { a, b in
      if !trimmedSearch.isEmpty {
        let needle = trimmedSearch.lowercased()
        let aExact = a.slug == needle || a.name.lowercased() == needle
        let bExact = b.slug == needle || b.name.lowercased() == needle
        if aExact != bExact { return aExact }
        let aPrefix = a.name.lowercased().hasPrefix(needle) || a.slug.hasPrefix(needle)
        let bPrefix = b.name.lowercased().hasPrefix(needle) || b.slug.hasPrefix(needle)
        if aPrefix != bPrefix { return aPrefix }
      }
      return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
    }
  }

  private var connectLine: String {
    if let waiting = apps.waitingFor {
      return "Finish signing in to \(apps.displayName(waiting)) in your browser. This list updates by itself."
    }
    let countText = apps.totalToolkits > 0 ? "Search all \(apps.totalToolkits) Composio apps · " : "Connect any Composio app · "
    return countText + "sign-in opens in your default browser on Composio's page, never in an agent's tab."
  }
  private var mcpConnected: Bool {
    guard let connector = ConnectorCatalog.byID("composio") else { return false }
    return OneClickConnect.shared.isConnected(connector)
  }

  private var composioStatus: String {
    if apps.on {
      let count: Int = apps.accounts.count
      let available = apps.totalToolkits > 0 ? " · \(apps.totalToolkits) available" : ""
      return "Key works · \(count) app" + (count == 1 ? "" : "s") + " connected" + available
    }
    if mcpConnected {
      return "Connected via Composio Marketplace MCP (x-consumer-api-key)"
    }
    return "Off · connects Gmail, Slack, Notion, Jira, Salesforce and hundreds more"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      SettingsCaption("Online apps", info: ConnectedApps.privacyText)
      VStack(spacing: 0) {
        SettingsListRow(
          name: "Composio",
          status: composioStatus,
          statusTint: (apps.on || mcpConnected) ? p.success : nil, divider: false, expandable: false
        ) {
          BrandLogo(.composio)
        } trailing: {
          if apps.on {
            BrokMenuButton("Composio actions", help: "Refresh, or turn off") {
              [
                BrokMenuItem.action("Refresh", disabled: busy) { refresh() },
                .divider,
                .action("Turn Off and Remove the Key", destructive: true) { turnOff() },
              ]
            } label: {
              InterfaceIcon(systemName: "ellipsis", size: 14).foregroundStyle(p.secondary)
            }
          }
        } live: {
          if !apps.on { setup.padding(.leading, 42) }
        } details: {
          EmptyView()
        }
        if apps.on { connected }
      }.frame(maxWidth: .infinity, alignment: .leading).settingsCard()
      if let status { Text(status).role(.meta).fixedSize(horizontal: false, vertical: true).padding(.leading, 2) }
    }
    .controlSize(.small)
    .task {
      apps.forgetFailedRead()
      guard apps.on else { return }
      do { try await apps.refresh() } catch { status = error.localizedDescription }
    }
    .brokConfirm(
      "Disconnect \(leaving.map { apps.displayName($0.app) } ?? "this app")?",
      isPresented: Binding(get: { leaving != nil }, set: { if !$0 { leaving = nil } }),
      message: "Composio deletes this connection and revokes its sign-in. Brok can no longer use it.",
      confirmTitle: "Disconnect",
      destructive: true
    ) {
      if let leaving { disconnect(leaving) }
    }
  }

  // MARK: before a key

  @ViewBuilder private var setup: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(ConnectedApps.setupText).role(.meta).fixedSize(horizontal: false, vertical: true)
      Text(ConnectedApps.privacyText).role(.meta).fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 8) {
        SecureField("Paste your Composio API key (ck_… or ak_…)", text: $key)
          .textFieldStyle(.brok)
          .onSubmit(turnOn)
          .accessibilityLabel("Composio API key")
        Button("Turn On", action: turnOn).buttonStyle(PrimaryButton()).disabled(key.isEmpty || busy)
      }
      HStack(spacing: 4) {
        Text("Consumer keys (ck_…) connect via connect.composio.dev/mcp (x-consumer-api-key); project keys (ak_…) use Composio REST API.").role(.micro)
        Link("Get a key", destination: URL(string: "https://connect.composio.dev")!).font(UIStyle.font(12))
      }
    }
  }

  // MARK: with a key

  @ViewBuilder private var connected: some View {
    ForEach(apps.accounts) { account in
      SettingsListRow(
        name: apps.displayName(account.app) + (account.label.isEmpty ? "" : " · \(account.label)"),
        status: account.statusWords,
        expandable: false
      ) {
        BrandLogo(Brand.app(account.app), name: apps.displayName(account.app))
      } trailing: {
        Button("Disconnect…") { leaving = account }
          .buttonStyle(QuietButton()).disabled(busy)
          .accessibilityLabel("Disconnect \(apps.displayName(account.app))")
      } live: {
        EmptyView()
      } details: {
        EmptyView()
      }
    }
    // Connect: searchable catalog of ALL Composio toolkits plus quick-connect chips and direct slug fallback.
    VStack(alignment: .leading, spacing: 10) {
      Text(connectLine).role(.meta).fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 8) {
        TextField("Search all Composio apps (Jira, Salesforce, Drive, Airtable…)", text: $search)
          .textFieldStyle(.brok)
          .onSubmit(runRemoteSearch)
          .onChange(of: search) { _, now in
            if now.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { remoteMatches = [] }
          }
          .accessibilityLabel("Search all Composio apps")
        if searchingRemote || apps.loadingToolkits {
          ProgressView().controlSize(.small)
        } else if !trimmedSearch.isEmpty {
          Button("Search", action: runRemoteSearch).buttonStyle(QuietButton())
        } else if !apps.toolkits.isEmpty {
          Button(browseAll ? "Hide list" : "Browse all (\(apps.toolkits.count))") { browseAll.toggle() }
            .buttonStyle(QuietButton())
        }
      }
      if trimmedSearch.isEmpty && !browseAll {
        if !offered.isEmpty {
          FlowChips(items: offered.map(\.slug)) { slug in
            connectChip(slug)
          }
        }
      } else {
        let matches = catalogMatches
        if !matches.isEmpty {
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
              ForEach(matches.prefix(120)) { toolkit in
                toolkitRow(toolkit)
              }
            }
          }
          .frame(maxHeight: 280)
          if matches.count > 120 {
            Text("Showing 120 of \(matches.count) matching apps. Type more to narrow down.").role(.micro)
          }
        } else if !searchingRemote && !apps.loadingToolkits {
          Text("No loaded toolkit matches “\(trimmedSearch)”. Press Search to query Composio, or connect by slug below.")
            .role(.micro)
        }
        if let directSlug = ConnectedApps.appSlug(trimmedSearch),
          !matches.contains(where: { $0.slug == directSlug })
        {
          HStack(spacing: 8) {
            Text("Connect custom slug “\(directSlug)” directly").role(.meta)
            Spacer()
            Button("Connect \(directSlug)…") { connect(directSlug) }
              .buttonStyle(QuietButton())
              .disabled(busy || apps.waitingFor != nil)
          }
        }
      }
    }
    .padding(.horizontal, 16).padding(.vertical, 12)
    .overlay(alignment: .top) { Rectangle().fill(p.line).frame(height: 1) }

    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Text("What Brok may do")
        Spacer()
        BrokSegmentedPicker(
          "What Brok may do",
          selection: $changes,
          options: [(false, "Read"), (true, "Read and change")]
        ).fixedSize()
          .onChange(of: changes) { _, on in GateSettings.shared.set(on, forKey: ComposioApps.changesKey) }
      }
      SettingsNote(changes
        ? "Searching and reading run without asking. Sending, creating, changing or deleting asks you every time, with exactly what will be sent; never on Autopilot."
        : "Brok only searches and reads. Other assistants need Connected apps in what they can use, and only read.")
      Toggle("Scheduled tasks may use these", isOn: $unattended).toggleStyle(SettingsToggleStyle())
        .onChange(of: unattended) { _, on in GateSettings.shared.set(on, forKey: ComposioApps.unattendedKey) }
      SettingsNote("Off by default. When on, schedules and watches may only read. Webhooks never use connected apps.")
    }
    .padding(.horizontal, 16).padding(.vertical, 12)
    .overlay(alignment: .top) { Rectangle().fill(p.line).frame(height: 1) }

    SettingsListRow(name: "Blocked tools", status: blocked.isEmpty ? "None" : blocked.joined(separator: ", ")) {
      SettingsGlyphTile(systemName: "hand.raised")
    } trailing: {
      EmptyView()
    } live: {
      EmptyView()
    } details: {
      ForEach(blocked, id: \.self) { slug in
        HStack(spacing: 8) {
          Text(slug).font(UIStyle.monoMeta).foregroundStyle(p.ink).lineLimit(1).truncationMode(.middle)
          Spacer(minLength: 0)
          Button("Unblock") { saveBlocked(blocked.filter { $0 != slug }) }
            .buttonStyle(QuietButton()).accessibilityLabel("Unblock \(slug)")
        }
      }
      HStack(spacing: 8) {
        TextField("Block a tool, such as GMAIL_SEND_EMAIL", text: $blockDraft)
          .textFieldStyle(.brok).onSubmit(block)
          .accessibilityLabel("Tool to block")
        Button("Block", action: block).buttonStyle(QuietButton()).disabled(ConnectedApps.toolSlug(blockDraft) == nil)
      }
    }
  }

  /// A suggested app with its logo.
  private func connectChip(_ slug: String) -> some View {
    let label = apps.displayName(slug)
    return Button {
      connect(slug)
    } label: {
      HStack(spacing: 6) {
        BrandLogo(Brand.app(slug), size: 16, name: label)
        Text(label).font(UIStyle.meta)
      }.padding(.horizontal, 10).padding(.vertical, 5)
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(p.line)).contentShape(RoundedRectangle(cornerRadius: 8))
    }.buttonStyle(.pressable).disabled(busy || apps.waitingFor != nil)
      .help("Sign in to \(label) in your browser")
      .accessibilityLabel("Connect \(label)")
  }

  private func toolkitRow(_ toolkit: ConnectedApps.Toolkit) -> some View {
    let connected = apps.accounts.contains { $0.app == toolkit.slug && $0.active }
    return HStack(spacing: 10) {
      BrandLogo(Brand.app(toolkit.slug), size: 22, name: toolkit.name)
      VStack(alignment: .leading, spacing: 1) {
        HStack(spacing: 6) {
          Text(toolkit.name).font(UIStyle.meta).foregroundStyle(p.ink).lineLimit(1)
          Text(toolkit.slug).font(UIStyle.monoMeta).foregroundStyle(p.faint).lineLimit(1)
        }
        if !toolkit.description.isEmpty {
          Text(toolkit.description).role(.micro).lineLimit(1)
        }
      }
      Spacer(minLength: 8)
      if connected {
        Label("Connected", systemImage: "checkmark").font(UIStyle.meta).foregroundStyle(p.success)
      } else {
        Button("Connect…") { connect(toolkit.slug) }
          .buttonStyle(QuietButton())
          .disabled(busy || apps.waitingFor != nil)
          .accessibilityLabel("Connect \(toolkit.name)")
      }
    }
    .padding(.horizontal, 8).padding(.vertical, 6)
    .background(p.track.opacity(0.45), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
  }

  // MARK: actions

  private func runRemoteSearch() {
    let q = trimmedSearch
    guard !q.isEmpty, !searchingRemote else { return }
    searchingRemote = true
    Task { @MainActor in
      defer { searchingRemote = false }
      do {
        remoteMatches = try await apps.searchToolkits(q)
        status = nil
      } catch {
        status = error.localizedDescription
      }
    }
  }

  private func turnOn() {
    let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !busy else { return }
    busy = true
    status = "Checking the key…"
    Task { @MainActor in
      defer { busy = false }
      do {
        if trimmed.hasPrefix("ck_"), let connector = ConnectorCatalog.byID("composio") {
          try await OneClickConnect.shared.connectKey(connector, key: trimmed)
          key = ""
          status = "Connected to Composio Marketplace via connect.composio.dev/mcp (x-consumer-api-key). Manage its tools above."
          return
        }
        try await apps.turnOn(key: trimmed)
        key = ""
        changes = ComposioApps.changesAllowed
        unattended = ComposioApps.unattendedAllowed
        status = "Works. Search or browse all Composio apps below."
      } catch {
        status = "That key did not work: \(error.localizedDescription)"
      }
    }
  }
  private func turnOff() {
    let removed = apps.turnOff()
    changes = false
    unattended = false
    search = ""
    remoteMatches = []
    browseAll = false
    status = removed
      ? "Turned off. Your key is removed from this Mac; apps you did not disconnect stay connected at Composio."
      : "Turned off, but Brok could not remove the key from the Keychain. Remove brok.composio in Keychain Access."
  }
  private func connect(_ app: String) {
    status = nil
    // Not `busy`: the sign-in can take minutes, and `waitingFor` already holds the button.
    Task { @MainActor in
      do {
        try await apps.connect(app: app)
        search = ""
      } catch { status = error.localizedDescription }
    }
  }
  private func disconnect(_ account: ConnectedApps.Account) {
    leaving = nil
    busy = true
    Task { @MainActor in
      defer { busy = false }
      do {
        try await apps.disconnect(account)
        status = "\(apps.displayName(account.app)) is disconnected and its sign-in revoked."
      } catch { status = error.localizedDescription }
    }
  }
  private func refresh() {
    busy = true
    Task { @MainActor in
      defer { busy = false }
      do {
        try await apps.refresh()
        try? await apps.refreshToolkits()
        status = nil
      } catch { status = error.localizedDescription }
    }
  }
  private func block() {
    guard ConnectedApps.toolSlug(blockDraft) != nil else { return }
    saveBlocked(blocked + [blockDraft])
    blockDraft = ""
  }
  private func saveBlocked(_ slugs: [String]) {
    ComposioApps.setBlocked(slugs)
    blocked = ComposioApps.blocked
  }
}
