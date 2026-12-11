import AppKit
import BrokKit
import SwiftUI

// MARK: - Full Composio Marketplace catalog

/// Native Marketplace backed by Composio's Catalog API (`GET /toolkits`, `GET /toolkits/categories`):
/// browse popular apps, jump by category section, search live across all toolkits, inspect app
/// details/tools, and connect directly from Brok.
struct ComposioMarketplaceView: View {
  @Binding var place: MarketplacePlace
  let query: String
  let onAddCustom: () -> Void
  let onShowBuiltInApps: () -> Void

  @ObservedObject private var composio = ComposioApps.shared
  @ObservedObject private var watch = ConnectionWatch.shared
  @Environment(\.palette) private var p

  @State private var remoteSearching = false
  @State private var remoteSearchTask: Task<Void, Never>?
  @State private var expandedSearch = false

  private static let columns = [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)]
  private static let sectionPreviewLimit = 6
  private static let popularLimit = 8

  private var searching: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

  private var sections: [ConnectedApps.ToolkitSection] {
    ConnectedApps.sections(toolkits: composio.toolkits, categories: composio.categories)
  }

  private var connectedToolkits: [ConnectedApps.Toolkit] {
    var seen: Set<String> = []
    return composio.accounts.compactMap { account -> ConnectedApps.Toolkit? in
      guard seen.insert(account.app).inserted else { return nil }
      if let found = composio.toolkit(account.app) { return found }
      return ConnectedApps.Toolkit(slug: account.app, name: composio.displayName(account.app))
    }
  }

  private var searchResults: [ConnectedApps.Toolkit] {
    ConnectedApps.search(toolkits: composio.toolkits, query: searching)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 24) {
      if searching.isEmpty, case .composioApp(let slug, let fallbackName) = place {
        ComposioAppDetailView(slug: slug, fallbackName: fallbackName, place: $place)
      } else if searching.isEmpty, case .composioCategory(let id, let title) = place {
        categoryPage(id: id, title: title)
      } else if !searching.isEmpty {
        searchPage
      } else {
        catalogHome
      }
    }
    .task {
      guard !RunMode.previewing else { return }
      await composio.ensureCatalogLoaded()
    }
    .onChange(of: query) { _, now in
      expandedSearch = false
      scheduleRemoteSearch(now)
    }
    .onDisappear {
      remoteSearchTask?.cancel()
    }
  }

  // MARK: Home (sections + popular + category bar)

  @ViewBuilder private var catalogHome: some View {
    let total = max(composio.totalToolkits, composio.toolkits.count)
    let activeCount = composio.accounts.filter(\.active).count
    let subtitle: String = {
      if composio.loadingToolkits && composio.toolkits.isEmpty {
        return "Loading apps and sections from your Composio catalog…"
      }
      if total > 0 {
        let secCount = sections.count
        let connPart = activeCount > 0 ? " · \(activeCount) connected" : ""
        let secPart = secCount > 0 ? " across \(secCount) sections" : ""
        return "\(total) apps from Composio\(secPart)\(connPart). Click any app to connect directly."
      }
      return "Browse and connect apps from your Composio catalog."
    }()

    SettingsPageHeader("Composio Marketplace", sentence: subtitle) {
      HStack(spacing: 6) {
        Button {
          Task { try? await composio.refreshCatalog() }
        } label: {
          if composio.loadingToolkits {
            ProgressView().controlSize(.small)
          } else {
            Image(systemName: "arrow.clockwise")
          }
        }
        .disabled(composio.loadingToolkits)
        .help("Refresh Composio catalog and connected accounts")
        .accessibilityLabel("Refresh Composio catalog")

        Button("Manage") { place = .yours }
          .help("Manage your Composio key, permissions and connected accounts")

        Button(action: onAddCustom) {
          Label("Add custom", systemImage: "plus")
        }
        .help("Add any app with an MCP server by its address")
        .accessibilityLabel("Add custom MCP server")
      }
    }

    if let waiting = composio.waitingFor {
      waitingBanner(for: waiting)
    }

    if let catalogError = composio.catalogError {
      errorBanner(catalogError)
    }

    if composio.loadingToolkits && composio.toolkits.isEmpty {
      HStack(spacing: 10) {
        ProgressView().controlSize(.small)
        Text("Loading apps from Composio…")
          .font(UIStyle.meta)
          .foregroundStyle(p.secondary)
      }
      .padding(.vertical, 28)
    } else if composio.toolkits.isEmpty {
      VStack(alignment: .leading, spacing: 10) {
        Text("No apps were returned by Composio's catalog.")
          .font(UIStyle.bodyStrong)
          .foregroundStyle(p.ink)
        HStack(spacing: 8) {
          Button("Reload catalog") {
            Task { try? await composio.refreshCatalog() }
          }
          .buttonStyle(PrimaryButton())
          Button("Check API key") { place = .yours }
            .buttonStyle(QuietButton())
        }
      }
      .padding(.vertical, 12)
    } else {
      let allSections = sections
      if !allSections.isEmpty {
        categoryPillBar(allSections, activeID: nil)
      }

      if !connectedToolkits.isEmpty {
        sectionBlock(title: "Connected", count: connectedToolkits.count, items: connectedToolkits)
      }

      let popular = Array(composio.toolkits.prefix(Self.popularLimit))
      if !popular.isEmpty {
        sectionBlock(title: "Popular", count: nil, items: popular)
      }

      ForEach(allSections) { section in
        let preview = MarketplaceRules.preview(section.toolkits, limit: Self.sectionPreviewLimit)
        sectionBlock(
          title: section.title,
          count: section.toolkits.count,
          items: preview.shown,
          seeAll: preview.more ? (id: section.id, title: section.title) : nil
        )
      }

      builtInAppsFooter
    }
  }

  // MARK: Category page

  @ViewBuilder private func categoryPage(id: String, title: String) -> some View {
    let allSections = sections
    let items = allSections.first(where: { $0.id == id })?.toolkits ?? []
    SettingsPageHeader(title, sentence: "\(items.count) app\(items.count == 1 ? "" : "s") in \(title)") {
      Button("All sections") { place = .apps }
        .help("Back to all Marketplace sections · Esc")
    }

    if !allSections.isEmpty {
      categoryPillBar(allSections, activeID: id)
    }

    if let waiting = composio.waitingFor {
      waitingBanner(for: waiting)
    }

    if composio.loadingToolkits && items.isEmpty {
      HStack(spacing: 10) {
        ProgressView().controlSize(.small)
        Text("Loading \(title)…").font(UIStyle.meta).foregroundStyle(p.secondary)
      }
      .padding(.vertical, 20)
    } else if items.isEmpty {
      Text("No apps found in \(title).")
        .font(UIStyle.meta)
        .foregroundStyle(p.secondary)
    } else {
      toolkitGrid(items)
    }
  }

  // MARK: Search results

  @ViewBuilder private var searchPage: some View {
    let matches = searchResults
    let shownCount = expandedSearch ? matches.count : min(matches.count, 60)

    SettingsPageHeader(
      "Apps",
      sentence: matches.isEmpty
        ? "No loaded Composio app matches “\(searching)”."
        : "\(matches.count) Composio app\(matches.count == 1 ? "" : "s") matching “\(searching)”."
    ) {
      HStack(spacing: 6) {
        if remoteSearching {
          ProgressView().controlSize(.small)
        } else {
          Button("Search live") { runRemoteSearchNow() }
            .help("Query Composio's catalog API directly for “\(searching)”")
        }
        Button(action: onAddCustom) {
          Label("Add custom", systemImage: "plus")
        }
      }
    }

    if let waiting = composio.waitingFor {
      waitingBanner(for: waiting)
    }

    if !matches.isEmpty {
      toolkitGrid(Array(matches.prefix(shownCount)))
      if matches.count > shownCount {
        Button("Show all \(matches.count) results") { expandedSearch = true }
          .buttonStyle(QuietButton())
      }
    }

    if let slug = ConnectedApps.appSlug(searching), !matches.contains(where: { $0.slug == slug }) {
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 2) {
          Text("Connect “\(slug)” directly")
            .font(UIStyle.bodyStrong)
            .foregroundStyle(p.ink)
          Text("Not in the loaded list? Connect this Composio toolkit slug directly.")
            .font(UIStyle.meta)
            .foregroundStyle(p.secondary)
        }
        Spacer(minLength: 8)
        capsule(composio.waitingFor == slug ? "Waiting…" : "Connect \(slug)", plus: composio.waitingFor != slug) {
          connect(slug)
        }
      }
      .padding(.horizontal, 14).padding(.vertical, 12)
      .background(p.track.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
      .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(p.line, lineWidth: UIStyle.hairline))
    }
  }

  // MARK: UI parts

  private func categoryPillBar(_ allSections: [ConnectedApps.ToolkitSection], activeID: String?) -> some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 6) {
        sectionPill("All", count: composio.toolkits.count, active: activeID == nil) {
          if activeID != nil { place = .apps }
        }
        ForEach(allSections) { section in
          sectionPill(section.title, count: section.toolkits.count, active: activeID == section.id) {
            place = .composioCategory(id: section.id, title: section.title)
          }
        }
      }
      .padding(.horizontal, 2)
      .padding(.vertical, 2)
    }
  }

  private func sectionPill(_ title: String, count: Int, active: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 5) {
        Text(title).font(active ? UIStyle.metaStrong : UIStyle.meta)
        Text("\(count)").font(UIStyle.font(11)).opacity(0.7)
      }
      .foregroundStyle(active ? p.onSolid : p.ink)
      .padding(.horizontal, 11).frame(height: 28)
      .background(active ? p.solid : p.track, in: Capsule())
      .overlay(Capsule().strokeBorder(active ? Color.clear : p.line, lineWidth: UIStyle.hairline))
      .contentShape(Capsule())
    }
    .buttonStyle(AssistantPressStyle())
  }

  private func sectionBlock(
    title: String,
    count: Int?,
    items: [ConnectedApps.Toolkit],
    seeAll: (id: String, title: String)? = nil
  ) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text(title).font(UIStyle.bodyStrong).foregroundStyle(p.ink).accessibilityAddTraits(.isHeader)
        if let count {
          Text("\(count)").font(UIStyle.meta).foregroundStyle(p.faint).accessibilityLabel("\(count) apps")
        }
        Spacer(minLength: 8)
        if let seeAll, let count {
          Button {
            place = .composioCategory(id: seeAll.id, title: seeAll.title)
          } label: {
            HStack(spacing: 3) {
              Text("See all \(count)")
              Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
            }
            .font(UIStyle.meta)
            .foregroundStyle(p.secondary)
          }
          .buttonStyle(.pressable)
          .accessibilityLabel("See all \(count) \(title) apps")
        }
      }
      .padding(.horizontal, 10)
      toolkitGrid(items)
    }
  }

  private func toolkitGrid(_ items: [ConnectedApps.Toolkit]) -> some View {
    LazyVGrid(columns: Self.columns, spacing: 8) {
      ForEach(items) { toolkit in
        toolkitTile(toolkit)
      }
    }
  }

  private func toolkitTile(_ toolkit: ConnectedApps.Toolkit) -> some View {
    let appAccounts = composio.accounts.filter { $0.app == toolkit.slug }
    let activeAccount = appAccounts.first(where: \.active)
    let issueAccount = activeAccount == nil ? appAccounts.first : nil
    let isWaiting = composio.waitingFor == toolkit.slug
    let errorMessage = composio.connectionErrors[toolkit.slug]

    let subtitle: String = {
      if let errorMessage { return errorMessage }
      if isWaiting { return "Finish signing in in your browser…" }
      if let issueAccount { return issueAccount.statusWords }
      if !toolkit.description.isEmpty { return toolkit.description }
      return toolkit.authSummary
    }()
    let subtitleColor: Color = {
      if errorMessage != nil { return p.danger }
      if issueAccount?.state.needsAttention == true { return p.warning }
      return p.secondary
    }()

    return HStack(spacing: 12) {
      Button {
        place = .composioApp(slug: toolkit.slug, name: toolkit.name)
      } label: {
        HStack(spacing: 12) {
          ComposioLogoTile(slug: toolkit.slug, name: toolkit.name, logoURL: toolkit.logo, size: 40)
          VStack(alignment: .leading, spacing: 2) {
            Text(toolkit.name)
              .font(UIStyle.bodyStrong)
              .foregroundStyle(p.ink)
              .lineLimit(1)
            Text(subtitle)
              .font(UIStyle.meta)
              .foregroundStyle(subtitleColor)
              .lineLimit(1)
              .help(subtitle)
          }
          Spacer(minLength: 4)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("Open \(toolkit.name) details")

      if isWaiting {
        HStack(spacing: 6) {
          ProgressView().controlSize(.small)
          Button {
            composio.cancelConnect()
          } label: {
            Image(systemName: "xmark")
              .font(.system(size: 10, weight: .semibold))
              .foregroundStyle(p.secondary)
              .frame(width: 22, height: 22)
              .background(p.track, in: Circle())
          }
          .buttonStyle(.pressable)
          .help("Cancel waiting for \(toolkit.name)")
          .accessibilityLabel("Cancel connecting \(toolkit.name)")
        }
      } else if activeAccount != nil {
        Button {
          place = .composioApp(slug: toolkit.slug, name: toolkit.name)
        } label: {
          Label("Connected", systemImage: "checkmark")
            .labelStyle(.titleAndIcon)
            .font(UIStyle.meta)
            .foregroundStyle(p.success)
        }
        .buttonStyle(.pressable)
        .help("Manage \(toolkit.name)")
      } else if toolkit.noAuth {
        Text("No auth")
          .font(UIStyle.meta)
          .foregroundStyle(p.faint)
          .padding(.horizontal, 10)
          .frame(height: 26)
          .background(p.track.opacity(0.6), in: Capsule())
      } else if issueAccount != nil {
        capsule("Reconnect") { connect(toolkit.slug) }
          .accessibilityLabel("Reconnect \(toolkit.name)")
      } else {
        capsule("Connect", plus: true) { connect(toolkit.slug) }
          .accessibilityLabel("Connect \(toolkit.name)")
      }
    }
    .padding(.horizontal, 10).padding(.vertical, 8)
    .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    .hoverWash(in: RoundedRectangle(cornerRadius: 14, style: .continuous))
  }

  private func waitingBanner(for slug: String) -> some View {
    HStack(spacing: 10) {
      ProgressView().controlSize(.small)
      Text("Finish signing in to \(composio.displayName(slug)) in your browser. This page updates automatically.")
        .font(UIStyle.meta)
        .foregroundStyle(p.ink)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 8)
      Button("Cancel") { composio.cancelConnect() }
        .buttonStyle(QuietButton())
    }
    .padding(.horizontal, 12).padding(.vertical, 10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(p.track, in: RoundedRectangle(cornerRadius: UIStyle.rowRadius, style: .continuous))
  }

  private func errorBanner(_ message: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Image(systemName: "exclamationmark.triangle")
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(p.warning)
        .accessibilityHidden(true)
      Text(message)
        .font(UIStyle.meta)
        .foregroundStyle(p.ink)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 8)
      Button("Try again") {
        Task { try? await composio.refreshCatalog() }
      }
      .buttonStyle(QuietButton())
      Button("Update key") { place = .yours }
        .buttonStyle(QuietButton())
    }
    .padding(.horizontal, 12).padding(.vertical, 10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(p.track, in: RoundedRectangle(cornerRadius: UIStyle.rowRadius, style: .continuous))
  }

  private var builtInAppsFooter: some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        Text("Direct MCP apps")
          .font(UIStyle.bodyStrong)
          .foregroundStyle(p.ink)
        Text("Prefer connecting directly to an app's own MCP server without Composio?")
          .font(UIStyle.meta)
          .foregroundStyle(p.secondary)
      }
      Spacer(minLength: 8)
      Button("Browse \(ConnectorCatalog.all.count) direct MCP apps", action: onShowBuiltInApps)
        .buttonStyle(QuietButton())
    }
    .padding(.horizontal, 14).padding(.vertical, 12)
    .background(p.track.opacity(0.45), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(p.line, lineWidth: UIStyle.hairline))
  }

  private func capsule(_ words: String, plus: Bool = false, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 5) {
        if plus {
          Image(systemName: "plus").font(.system(size: 10, weight: .semibold)).accessibilityHidden(true)
        }
        Text(words)
      }
      .font(UIStyle.meta)
      .foregroundStyle(p.ink)
      .padding(.horizontal, 14).frame(height: 28)
      .background(p.track, in: Capsule())
      .contentShape(Capsule())
    }
    .buttonStyle(AssistantPressStyle())
  }

  // MARK: Actions

  private func connect(_ slug: String) {
    Task { @MainActor in
      try? await composio.connect(app: slug)
    }
  }

  private func scheduleRemoteSearch(_ raw: String) {
    remoteSearchTask?.cancel()
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count >= 2, composio.on, !RunMode.previewing else {
      remoteSearching = false
      return
    }
    remoteSearchTask = Task { @MainActor in
      try? await Task.sleep(nanoseconds: 350_000_000)
      guard !Task.isCancelled else { return }
      remoteSearching = true
      defer { remoteSearching = false }
      _ = try? await composio.searchToolkits(trimmed)
    }
  }

  private func runRemoteSearchNow() {
    let trimmed = searching
    guard !trimmed.isEmpty, !remoteSearching else { return }
    remoteSearchTask?.cancel()
    remoteSearching = true
    Task { @MainActor in
      defer { remoteSearching = false }
      _ = try? await composio.searchToolkits(trimmed)
    }
  }
}
