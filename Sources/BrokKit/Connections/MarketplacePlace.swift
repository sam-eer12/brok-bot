import Foundation

/// Where the Marketplace is (`ShellSection.marketplace`): one of its three places, a group's every
/// app (See all), an app the person added (Your apps) or On this Mac. Pure, so checked in
/// AssistantCoreChecks.
public enum MarketplacePlace: Hashable, Sendable {
  case apps, teams, plugins, mac
  /// The apps the person connected, to manage: each one's tools, sign-in and Remove, and Composio's
  /// key. Settings › Connections held it before apps and plugins left Settings for the Marketplace.
  case yours
  /// One group's every app, from its See all on Apps.
  case category(ConnectorCatalog.Category)
  /// One Composio catalog category section, from its See all or category pill on Apps.
  case composioCategory(id: String, title: String)
  /// An app the person added, by its catalog id.
  case app(String)
  /// A Composio catalog app's detail page, by its toolkit slug and display name.
  case composioApp(slug: String, name: String)

  /// How many apps a group shows on Apps before See all.
  public static let preview = 4

  public var label: String {
    switch self {
    case .apps: return "Apps"
    case .teams: return "Teams"
    case .plugins: return "Plugins"
    case .mac: return "On this Mac"
    case .yours: return "Your apps"
    case .category(let category): return category.title
    case .composioCategory(_, let title): return title
    case .app(let id): return ConnectorCatalog.all.first { $0.id == id }?.name ?? "App"
    case .composioApp(let slug, let name): return name.isEmpty ? ConnectedApps.name(slug) : name
    }
  }
  /// The header's trail under "Marketplace": a group or Composio app sits under Apps; every other
  /// place is a row of the column, so it stands alone.
  public var levels: [String] {
    switch self {
    case .category, .composioCategory, .composioApp:
      return [MarketplacePlace.apps.label, label]
    default:
      return [label]
    }
  }
  /// Where the trail's parent and Esc go: Apps from a group or Composio app, nowhere from a column row.
  public var parent: MarketplacePlace? {
    switch self {
    case .category, .composioCategory, .composioApp:
      return .apps
    default:
      return nil
    }
  }
  /// The column row that holds the selection: a group's page keeps Apps selected.
  public var columnRow: MarketplacePlace {
    switch self {
    case .category, .composioCategory:
      return .apps
    default:
      return self
    }
  }
}

/// The Marketplace's pure rules: what a group shows before See all, and the order of Your apps.
public enum MarketplaceRules {
  /// A group on Apps: its first `limit` items, and whether See all has more to show.
  public static func preview<Item>(_ items: [Item], limit: Int = MarketplacePlace.preview) -> (shown: [Item], more: Bool) {
    (Array(items.prefix(max(0, limit))), items.count > max(0, limit))
  }
  /// Your apps: every app the person added, what needs them first, then what is being tested,
  /// what works and what is off; the catalog's order within each. An app not set up is not theirs.
  public static func yourApps(_ apps: [(id: String, state: ConnectionState)]) -> [String] {
    func rank(_ state: ConnectionState) -> Int? {
      switch state {
      case .needsAttention: return 0
      case .testing: return 1
      case .working: return 2
      case .off: return 3
      case .notSetUp: return nil
      }
    }
    return apps.enumerated()
      .compactMap { index, app in rank(app.state).map { (rank: $0, index: index, id: app.id) } }
      .sorted { ($0.rank, $0.index) < ($1.rank, $1.index) }
      .map(\.id)
  }
}
