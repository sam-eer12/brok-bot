import BrokKit
import SwiftUI

/// What the sidebar's + creates: a new Brok (another assistant, through its name card, ⌃⌘N)
/// or a team (the New team sheet). The title bar's + and the rail's + tile open these two items.
struct SidebarCreateItems: View {
  /// The tooltip and the accessibility label of either +.
  static let label = "New Brok or team"
  @BrokMenuBuilder static func menuItems() -> [BrokMenuItem] {
    BrokMenuItem.action("New Brok", icon: "person.badge.plus") {
      NotificationCenter.default.post(name: AssistantSidebarState.newAssistant, object: nil)
    }
    BrokMenuItem.action("New team", icon: "person.2") {
      TeamSheets.shared.present(.newTeam(.home))
    }
  }
  var body: some View {
    Button("New Brok", systemImage: "person.badge.plus") {
      NotificationCenter.default.post(name: AssistantSidebarState.newAssistant, object: nil)
    }
    Button("New team", systemImage: "person.2") { TeamSheets.shared.present(.newTeam(.home)) }
  }
}

/// The rail's + tile, under the faces: the rail has no room for the title bar's + or for the
/// list's New Brok row, so this one tile opens both items. Both open a dialog
/// (`NewBrokSheet`, `NewTeamSheet`), so the rail stays as it is.
struct RailCreateTile: View {
  var selection: Namespace.ID
  @State private var hovered = false
  @Environment(\.palette) private var p
  var body: some View {
    BrokMenuButton(SidebarCreateItems.label, help: "\(SidebarCreateItems.label) · ⌃⌘N for a new Brok", leading: true) {
      SidebarCreateItems.menuItems()
    } label: {
      SidebarRowLabel(SidebarCreateItems.label) {
        InterfaceIcon(systemName: "plus", size: 16).foregroundStyle(hovered ? p.ink : p.secondary)
      }
    }
    .buttonStyle(AssistantListRowStyle(selected: false, hovered: hovered, selection: selection, fitsContent: true))
    .sidebarRailCentred(true)
    .onHover { hovered = $0 }
  }
}
