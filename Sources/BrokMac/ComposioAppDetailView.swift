import AppKit
import BrokKit
import SwiftUI

// MARK: - Composio app detail page

/// Full detail view for a single Composio catalog app: connection status, direct connect /
/// disconnect controls, category tags, auth details, and live tool preview.
struct ComposioAppDetailView: View {
  let slug: String
  let fallbackName: String
  @Binding var place: MarketplacePlace

  @ObservedObject private var composio = ComposioApps.shared
  @ObservedObject private var watch = ConnectionWatch.shared
  @Environment(\.palette) private var p

  @State private var leaving: ConnectedApps.Account?
  @State private var disconnecting = false
  @State private var tools: [ConnectedApps.Tool] = []
  @State private var totalTools = 0
  @State private var loadingTools = false
  @State private var toolsError: String?

  private var toolkit: ConnectedApps.Toolkit? { composio.toolkit(slug) }
  private var displayName: String {
    if let name = toolkit?.name, !name.isEmpty { return name }
    return fallbackName.isEmpty ? composio.displayName(slug) : fallbackName
  }
  private var appAccounts: [ConnectedApps.Account] {
    composio.accounts.filter { $0.app == slug }
  }
  private var hasActiveAccount: Bool { appAccounts.contains(where: \.active) }
  private var isWaiting: Bool { composio.waitingFor == slug }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack(spacing: 16) {
        ComposioLogoTile(slug: slug, name: displayName, logoURL: toolkit?.logo, size: 56)
        VStack(alignment: .leading, spacing: 3) {
          Text(displayName)
            .font(UIStyle.title)
            .foregroundStyle(p.ink)
            .accessibilityAddTraits(.isHeader)
          if let desc = toolkit?.description, !desc.isEmpty {
            Text(desc)
              .font(UIStyle.body)
              .foregroundStyle(p.secondary)
              .fixedSize(horizontal: false, vertical: true)
          } else {
            Text("Connect \(displayName) through Composio.")
              .font(UIStyle.body)
              .foregroundStyle(p.secondary)
          }
        }
      }

      if let cats = toolkit?.categories, !cats.isEmpty {
        FlowChips(items: cats) { category in
          let catID = ConnectedApps.categorySlug(category)
          let catTitle = ConnectedApps.humanizeCategory(category)
          Button {
            place = .composioCategory(id: catID, title: catTitle)
          } label: {
            Text(catTitle)
              .font(UIStyle.font(11))
              .foregroundStyle(p.secondary)
              .padding(.horizontal, 10).frame(height: 24)
              .background(p.track, in: Capsule())
              .contentShape(Capsule())
          }
          .buttonStyle(.pressable)
        }
      }

      if isWaiting {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text("Finish signing in to \(displayName) in your browser. This page updates automatically.")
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
      } else if let error = composio.connectionErrors[slug] {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Image(systemName: "exclamationmark.triangle")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(p.danger)
            .accessibilityHidden(true)
          Text(error)
            .font(UIStyle.meta)
            .foregroundStyle(p.danger)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(p.track, in: RoundedRectangle(cornerRadius: UIStyle.rowRadius, style: .continuous))
      } else if let primary = appAccounts.first {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Image(systemName: primary.state.needsAttention ? "exclamationmark.triangle" : primary.active ? "checkmark" : "circle")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(primary.state.needsAttention ? p.warning : primary.active ? p.success : p.faint)
            .accessibilityHidden(true)
          Text(primary.statusWords)
            .font(UIStyle.meta)
            .foregroundStyle(p.ink)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(p.track, in: RoundedRectangle(cornerRadius: UIStyle.rowRadius, style: .continuous))
      }

      HStack(spacing: 8) {
        if toolkit?.noAuth == true {
          Text("No sign-in required")
            .font(UIStyle.meta)
            .foregroundStyle(p.secondary)
        } else if isWaiting {
          Button("Cancel sign-in") { composio.cancelConnect() }
            .buttonStyle(QuietButton())
        } else if hasActiveAccount {
          Button("Connect another account") { connectNow() }
            .buttonStyle(QuietButton())
          Button("Manage in Your apps") { place = .yours }
            .buttonStyle(QuietButton())
        } else {
          Button("Connect \(displayName)") { connectNow() }
            .buttonStyle(PrimaryButton())
        }
      }

      if !appAccounts.isEmpty {
        VStack(alignment: .leading, spacing: 8) {
          Text("Connected accounts")
            .font(UIStyle.bodyStrong)
            .foregroundStyle(p.ink)
          VStack(spacing: 0) {
            ForEach(Array(appAccounts.enumerated()), id: \.element.id) { idx, account in
              HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                  Text(account.label.isEmpty ? displayName : "\(displayName) · \(account.label)")
                    .font(UIStyle.bodyStrong)
                    .foregroundStyle(p.ink)
                  Text(account.statusWords)
                    .font(UIStyle.meta)
                    .foregroundStyle(account.active ? p.success : account.state.needsAttention ? p.warning : p.secondary)
                }
                Spacer(minLength: 8)
                Button("Disconnect…") { leaving = account }
                  .buttonStyle(QuietButton())
                  .disabled(disconnecting)
              }
              .padding(.horizontal, 12).padding(.vertical, 10)
              .overlay(alignment: .top) {
                if idx > 0 { Rectangle().fill(p.hairline).frame(height: 0.5) }
              }
            }
          }
          .settingsCard()
        }
      }

      Rectangle().fill(p.line).frame(height: UIStyle.hairline)

      Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
        factRow("Signs in with", toolkit?.authSummary ?? "Composio sign-in")
        GridRow {
          Text("Toolkit slug").font(UIStyle.meta).foregroundStyle(p.secondary)
          Text(slug).font(UIStyle.mono(12)).foregroundStyle(p.ink).textSelection(.enabled)
        }
        if let count = toolkit?.toolsCount, count > 0 {
          factRow("Tools", "\(count) actions")
        }
        if let triggers = toolkit?.triggersCount, triggers > 0 {
          factRow("Triggers", "\(triggers)")
        }
        if let appURL = toolkit?.appURL, let url = URL(string: appURL) {
          GridRow {
            Text("Website").font(UIStyle.meta).foregroundStyle(p.secondary)
            Link(url.host ?? appURL, destination: url).font(UIStyle.meta)
          }
        }
      }

      toolsSection
    }
    .frame(maxWidth: 680, alignment: .leading)
    .task(id: slug) {
      guard !RunMode.previewing else { return }
      await loadTools()
    }
    .brokConfirm(
      "Disconnect \(displayName)?",
      isPresented: Binding(get: { leaving != nil }, set: { if !$0 { leaving = nil } }),
      message: "Composio deletes this connection and revokes its sign-in. Brok can no longer use it.",
      confirmTitle: "Disconnect",
      destructive: true
    ) {
      if let account = leaving { disconnect(account) }
    }
  }

  @ViewBuilder private var toolsSection: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text("Available tools")
          .font(UIStyle.bodyStrong)
          .foregroundStyle(p.ink)
          .accessibilityAddTraits(.isHeader)
        if totalTools > 0 {
          Text("\(totalTools)").font(UIStyle.meta).foregroundStyle(p.faint)
        }
        Spacer()
        if loadingTools {
          ProgressView().controlSize(.small)
        }
      }

      if let toolsError {
        Text(toolsError)
          .font(UIStyle.meta)
          .foregroundStyle(p.secondary)
      } else if !tools.isEmpty {
        VStack(spacing: 0) {
          ForEach(Array(tools.prefix(25).enumerated()), id: \.element.slug) { idx, tool in
            HStack(alignment: .top, spacing: 10) {
              VStack(alignment: .leading, spacing: 2) {
                Text(tool.name)
                  .font(UIStyle.metaStrong)
                  .foregroundStyle(p.ink)
                  .lineLimit(1)
                if !tool.description.isEmpty {
                  Text(tool.description)
                    .font(UIStyle.meta)
                    .foregroundStyle(p.secondary)
                    .lineLimit(2)
                }
              }
              Spacer(minLength: 8)
              Text(tool.kind == .read ? "Read" : "Write")
                .font(UIStyle.font(11))
                .foregroundStyle(tool.kind == .read ? p.secondary : p.warning)
                .padding(.horizontal, 7).frame(height: 20)
                .background(p.track, in: Capsule())
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .overlay(alignment: .top) {
              if idx > 0 { Rectangle().fill(p.hairline).frame(height: 0.5) }
            }
          }
        }
        .settingsCard()
        if totalTools > 25 {
          Text("Showing 25 of \(totalTools) tools.")
            .font(UIStyle.meta)
            .foregroundStyle(p.faint)
        }
      } else if !loadingTools {
        Text("No tools listed yet for \(displayName).")
          .font(UIStyle.meta)
          .foregroundStyle(p.secondary)
      }
    }
    .padding(.top, 4)
  }

  private func factRow(_ label: String, _ value: String) -> some View {
    GridRow {
      Text(label).font(UIStyle.meta).foregroundStyle(p.secondary)
      Text(value).font(UIStyle.meta).foregroundStyle(p.ink).fixedSize(horizontal: false, vertical: true)
    }
  }

  private func connectNow() {
    Task { @MainActor in
      try? await composio.connect(app: slug)
    }
  }

  private func disconnect(_ account: ConnectedApps.Account) {
    leaving = nil
    disconnecting = true
    Task { @MainActor in
      defer { disconnecting = false }
      try? await composio.disconnect(account)
    }
  }

  private func loadTools() async {
    guard composio.on else { return }
    loadingTools = true
    toolsError = nil
    defer { loadingTools = false }
    do {
      let listed = try await composio.tools(app: slug, query: nil)
      tools = listed.tools
      totalTools = listed.total
    } catch {
      toolsError = "Could not load tools: \(error.localizedDescription)"
    }
  }
}
