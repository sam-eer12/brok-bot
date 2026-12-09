import BrokKit
import SwiftUI

/// Brok's face where it is drawn small and still (the rail, the top of its chat when the live
/// hologram is off): the hologram's five orbits, as the header film ends on them, and the bright
/// core. It glows only where it greets. It costs nothing on screen; the live hologram stays where
/// it runs.
struct BrokHologramMark: View {
  var size: CGFloat
  /// While Brok works its orbits turn, a full turn in 14 seconds (still under Reduce Motion
  /// and in previews).
  var turning = false
  /// The halo and glow, for the welcome only; everywhere else the mark stays flat.
  var glows = false
  /// A look's own colour (the customise sheet's tiles); nil is the theme's.
  var tint: Color? = nil
  @Environment(\.palette) var p
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.brokReducedEffects) private var previewReducedEffects
  var body: some View {
    // Babbage: working while the orbits used to turn; the tint of a hologram look is retired.
    BabbageAvatar(size: size, mood: turning ? .working : .awake, glows: glows)
      .frame(width: size, height: size).accessibilityHidden(true)
  }
}

/// A round icon button (Brok's header): a `track` disc, the hover wash on
/// hover and the pressed wash while held.
struct RoundIconButtonStyle: ButtonStyle {
  var size: CGFloat = 32
  func makeBody(configuration: Configuration) -> some View {
    RoundIconBody(configuration: configuration, size: size)
  }
  private struct RoundIconBody: View {
    let configuration: ButtonStyleConfiguration
    let size: CGFloat
    @State private var hovered = false
    @Environment(\.palette) var p
    @Environment(\.isEnabled) var enabled
    var body: some View {
      configuration.label.frame(width: size, height: size)
        .background(Circle().fill(configuration.isPressed ? p.selected : hovered && enabled ? p.hover : p.track))
        .contentShape(Circle()).onHover { hovered = $0 }
        .opacity(enabled ? 1 : 0.5)
        .pressFeedback(configuration.isPressed)
    }
  }
}

/// Call in Brok's full header: a voice conversation (hold to talk, replies read aloud), and
/// End the call while one is on. The ⋯ menu's Voice Conversation is the same switch.
struct BrokCallButton: View {
  @ObservedObject var controller: RelayController
  let name: String
  @Environment(\.palette) var p
  var body: some View {
    Button { controller.callMode.toggle() } label: {
      InterfaceIcon(systemName: controller.callMode ? "phone.down.fill" : "phone.fill", size: 13)
        .foregroundStyle(controller.callMode ? p.danger : p.ink)
    }.buttonStyle(RoundIconButtonStyle(size: 30))
      .help(controller.callMode ? "End the call" : "Call \(name) · hold to talk, replies are read aloud")
      .accessibilityLabel(controller.callMode ? "End the call" : "Call \(name)")
  }
}

/// Routes sidebar requests, including old Agents requests, to Brok.
@MainActor enum SidebarPlaces {
  /// View › Brok ⌃1: the place's raw `SidebarMode` value in `mode`.
  static let go = Notification.Name("BrokSidebarGo")
  /// Shows Brok with its assistants.
  static func show(_ mode: SidebarMode, browser: BrowserModel) {
    // The main bot's chat shows in place of Settings and the Marketplace.
    if browser.showSettings { browser.showSettings = false }
    if browser.showMarketplace { browser.showMarketplace = false }
    switch mode {
    case .assistants, .brok:
      // Brok's own chat: another assistant answering there gives way first (refused mid-reply).
      if let relay = BrokSurface.controller?.relay, let main = relay.team.main, relay.team.activeID != main.id,
        !relay.openAssistant(main.id) { return }
      BrokRouter.showFull()
    }
  }
}


/// The sidebar's rail, under the title bar: Brok (with its crew) and Agents, the two places the
/// panel beside it lists one at a time, then History; Settings and the person's initial at its
/// foot. A click shows that place and its list. Brok's button carries its state as a dot (amber
/// Needs you, accent a reply you have not seen or one on its way) and counts the tasks at work; a
/// dragged tab held on it springs its list open (AssistantDrop).
struct SidebarRail: View {
  @ObservedObject var browser: BrowserModel
  @ObservedObject var agent: AgentModel
  var mode: SidebarMode
  var choose: (SidebarMode) -> Void
  @ObservedObject private var hub: AgentHub
  @ObservedObject private var drop = AssistantDrop.shared
  @ObservedObject private var chatSetup = BrokChatSetup.shared
  @ObservedObject private var surface = BrokSurface.main
  @ObservedObject private var network = NetworkMonitor.shared
  @Environment(\.palette) var p
  init(browser: BrowserModel, agent: AgentModel, mode: SidebarMode, choose: @escaping (SidebarMode) -> Void) {
    self.browser = browser
    self.agent = agent
    self.mode = mode
    self.choose = choose
    hub = agent.hub
  }
  var body: some View {
    let relay = BrokSurface.controller?.relay
    VStack(spacing: 8) {
      if let relay {
        marked(on: mode == .brok) {
        BrokRailButton(relay: relay, agent: agent, hub: hub, selected: mode == .brok, online: network.online,
                         unread: surface.unread, lit: drop.springing) { choose(.brok) }
          .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(AgentBubbleLayer.space)) } action: {
            AssistantDrop.shared.switchFrame = $0
          }
        }
      } else {
        Button { choose(.brok) } label: { InterfaceIcon(systemName: BrokRailButton.symbol, size: 16) }
          .buttonStyle(RailButtonStyle(selected: mode == .brok)).help(SidebarMode.brok.help)
          .accessibilityLabel("Brok").accessibilityAddTraits(mode == .brok ? .isSelected : [])
      }
      Rectangle().fill(p.line).frame(width: 22, height: 1).padding(.vertical, 4).accessibilityHidden(true)
      Spacer(minLength: 8)
      Button { browser.showMarketplace = true } label: { InterfaceIcon(systemName: "square.grid.2x2.badge.plus", size: 16) }
        .buttonStyle(RailButtonStyle(selected: browser.showMarketplace)).help("Marketplace").accessibilityLabel("Marketplace")
      Button { browser.showSettings = true } label: { Image(systemName: "gearshape").font(.system(size: 15)) }
        .buttonStyle(RailButtonStyle(selected: false)).help("Settings").accessibilityLabel("Settings")
      if let name = chatSetup.state.personName, let initial = name.first {
        Text(String(initial).uppercased()).font(UIStyle.font(12, weight: .semibold)).foregroundStyle(.white)
          .frame(width: 28, height: 28).background(p.userBubble, in: Circle())
          .help("Brok calls you \(name)").accessibilityLabel("You: \(name)").padding(.top, 2)
      }
    }.frame(width: 52).padding(.bottom, 6)
      .accessibilityElement(children: .contain).accessibilityLabel("Places")
      .onAppear {
        // The name lives with the chat setup, read from the library once (never while drawing).
        if let relay { _ = chatSetup.personName(relay) }
      }
  }
  /// A rail button across the rail's width, with a 3-point ink bar on the rail's leading edge
  /// beside its icon while its place shows (rounded on its inner side, like a tab marker).
  private func marked<Content: View>(on: Bool, @ViewBuilder _ content: () -> Content) -> some View {
    content().frame(width: 52)
      .overlay(alignment: .topLeading) {
        if on {
          UnevenRoundedRectangle(bottomTrailingRadius: 2, topTrailingRadius: 2, style: .continuous)
            .fill(p.ink).frame(width: 3, height: 20).padding(.top, 7).allowsHitTesting(false).accessibilityHidden(true)
        }
      }
  }
}
/// Brok's rail button: the chats place, with Brok's state as a dot.
private struct BrokRailButton: View {
  static let symbol = "bubble.left"
  @ObservedObject var relay: RelayOrchestrator
  @ObservedObject var agent: AgentModel
  @ObservedObject var hub: AgentHub
  let selected: Bool
  let online: Bool
  let unread: Bool
  /// A dragged tab waits on it.
  var lit = false
  let action: () -> Void
  @ObservedObject private var tray = BrokTray.shared
  @ObservedObject private var rowState = AssistantRowState.shared
  @Environment(\.palette) var p
  var body: some View {
    let status = BrokSurface.status(relay: relay, agent: agent, hub: hub, online: online, unread: unread)
    let name = relay.team.main?.name ?? RelayTeam.mainName
    // A row of Brok's list marked unread lights the dot too, and its words name whose reply it is
    // ("New reply from Scout"), as the sidebar's switch did.
    let marked: String? = relay.team.profiles.first { rowState.unread.contains($0.id) }?.name
    let extra: String = marked.flatMap { AssistantBoard.words(.unread($0)) }.map { " · " + $0 } ?? ""
    Button(action: action) {
      // A place, drawn like the rail's other places. Brok's face is its row and its chat's top.
      InterfaceIcon(systemName: Self.symbol, size: 16)
        .overlay(alignment: .topTrailing) {
          if let dot = dot(status) ?? (marked != nil ? p.accent : nil) {
            Circle().fill(dot).frame(width: 8, height: 8).overlay(Circle().strokeBorder(p.sidebar, lineWidth: 1.5))
              .offset(x: 3, y: -3)
          }
        }
    }.buttonStyle(RailButtonStyle(selected: selected, lit: lit))
      .help("\(name) · \(SidebarMode.brok.shortcut) · \(status.spoken)\(extra)")
      .accessibilityLabel(name).accessibilityValue(status.spoken + extra)
      .accessibilityAddTraits(selected ? .isSelected : [])
      .contextMenu { BrokRowMenuItems(name: name) }
  }
  private func dot(_ status: BrokStatus) -> Color? {
    switch status {
    case .needsYou: return p.warning
    case .unread, .replying: return p.accent
    default: return nil
    }
  }
}
/// A rail button: a 34-point target, the raised plate while its place
/// is listed, the hover and pressed washes otherwise (`lit`: the hover wash while a dragged tab
/// waits on it).
private struct RailButtonStyle: ButtonStyle {
  var selected: Bool
  var lit = false
  func makeBody(configuration: Configuration) -> some View {
    RailBody(configuration: configuration, selected: selected, lit: lit)
  }
  private struct RailBody: View {
    let configuration: ButtonStyleConfiguration
    let selected: Bool
    let lit: Bool
    @State private var hovered = false
    @Environment(\.palette) var p
    var body: some View { icon.onHover { hovered = $0 } }
    private var icon: some View {
      let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
      return configuration.label.foregroundStyle(selected ? p.ink : p.secondary)
        .frame(width: 34, height: 34).contentShape(shape)
        .background {
          ZStack {
            if selected {
              shape.fill(p.raised).shadow(color: p.shadow(0.45), radius: 2.5, y: 1)
            } else if configuration.isPressed {
              shape.fill(p.selected)
            } else if hovered || lit {
              shape.fill(p.hover)
            }
          }
        }
    }
  }
}
/// The panel beside the rail, with no title row (the rail says where you are): Brok lists its
/// row, the pages it uses, its crew and what is coming up; Agents the overview, New task, the
/// tasks at work and every AI app with its task chats; Browser New tab, the pinned tiles, the pages
/// Brok uses and the tabs.
struct SidebarPanel: View {
  let mode: SidebarMode
  @ObservedObject var browser: BrowserModel
  @ObservedObject var agent: AgentModel
  var selection: Namespace.ID
  @ObservedObject private var updates = Updates.shared
  var body: some View {
    VStack(spacing: 0) {
      switch mode {
      case .assistants: AgentsPanelList(browser: browser, agent: agent, hub: agent.hub, selection: selection)
      case .brok:
        SidebarPanelScroll {
          if let relay = BrokSurface.controller?.relay {
            BrokPanelList(relay: relay, browser: browser, agent: agent, hub: agent.hub, selection: selection)
          } else {
            BrokTabRow(browser: browser, agent: agent, selection: selection)
          }
        }
      }
      if updates.pending != nil { UpdateButton(wide: true).padding(.top, 8) }
    }.padding(.bottom, 6)
  }
}

/// The part of the panel that scrolls. A list keeps anything pinned below it outside this.
struct SidebarPanelScroll<Content: View>: View {
  @ViewBuilder var content: Content
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) { content }
        .padding(.top, 2).padding(.bottom, 12)
    }.scrollIndicators(.automatic).frame(maxHeight: .infinity)
      // Where a carried tab may land on a row (AssistantDrop).
      .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(AgentBubbleLayer.space)) } action: {
        AssistantDrop.shared.listFrame = $0
      }
  }
}


/// Brok's list, its crew in one place: Brok's tile, which is the main assistant's row (its
/// state, its details card under it, the pages it and your own tasks use, its computer); the teams
/// as contacts; the assistant list (`AssistantSidebarList`: pins, sections, hidden rows, the row
/// menu, each row's details card, pages and computer, New assistant); then Coming up, the next
/// three reminders and scheduled requests. Their work shows inside Brok's one conversation and in
/// Now beside it.
struct BrokPanelList: View {
  @ObservedObject var relay: RelayOrchestrator
  @ObservedObject var browser: BrowserModel
  @ObservedObject var agent: AgentModel
  @ObservedObject var hub: AgentHub
  var selection: Namespace.ID
  @ObservedObject private var tray = BrokTray.shared
  @ObservedObject private var placement = BrokSurface.main.placement
  @ObservedObject private var board = AssistantSidebarState.shared
  @ObservedObject private var drag = AssistantDragController.shared
  @Environment(\.palette) private var p
  /// The rail keeps the pictures: Brok, the three places, the teams and the assistants' faces.
  /// The pages they use, New assistant and Coming up need the list.
  @Environment(\.sidebarRail) private var rail
  var body: some View {
    let mainID: String? = relay.team.main?.id
    let upcoming = relay.reminders
      .filter { !rail && !TodoBoard.isReminder($0.id) && $0.paused != true && $0.due > Date() }
      .sorted { $0.due < $1.due }.prefix(3)
    VStack(alignment: .leading, spacing: 2) {
      BrokContactRow(relay: relay, browser: browser, agent: agent, selection: selection)
      if !rail {
        HandedPageRows(browser: browser, selection: selection)
        // The pages Brok and your own tasks use; every other assistant's show under its row.
        BrokChildRows(browser: browser, board: browser.agentTabs, selection: selection,
                        except: Set(relay.team.profiles.map(\.id).filter { $0 != mainID }))
      }
      // The bots the person made sit straight under the main bot, with no caption.
      // The rest of the crew: the teams as contacts, then every other assistant in the list.
      VStack(alignment: .leading, spacing: 2) {
        ForEach(relay.team.teams, id: \.id) { group in
          TeamContactRow(relay: relay, group: group, selection: selection,
                         selected: relay.activeTeamID == group.id && browser.section == ShellSection.brok && placement.view == .chat,
                         dropping: drag.drag?.over == "team:\(group.id)" && drag.refusal(over: "team:\(group.id)", relay: relay) == nil) {
            _ = relay.openTeam(group.id)
            BrokRouter.showFull()
          }
            .contextMenu { TeamMenuItems(relay: relay, group: group) { AssistantConfirm.renameTeam(relay, group) } }
        }
        AssistantSidebarList(browser: browser, agent: agent, selection: selection, includesMain: false)
        // The rail has room for neither that row nor the title bar's +: one + tile opens both.
        if rail { RailCreateTile(selection: selection) }
      }
      // Rows dragged from the list below land on the teams here.
      .coordinateSpace(name: AssistantDragController.space)
      .onPreferenceChange(AssistantRowFrameKey.self) { drag.frames = $0 }
      if !upcoming.isEmpty {
        SidebarCaption("Coming up").padding(.top, 10)
        ForEach(Array(upcoming), id: \.id) { reminder in
          SidebarReminderRow(reminder: reminder)
        }
      }
    }
  }
  /// As Messages dates a conversation: the time today, Yesterday, the weekday this week, else the date.
  static func when(_ date: Date) -> String {
    let calendar = Calendar.current
    if calendar.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
    if calendar.isDateInYesterday(date) { return "Yesterday" }
    if let days = calendar.dateComponents([.day], from: date, to: Date()).day, days < 7 {
      return date.formatted(.dateTime.weekday(.abbreviated))
    }
    return date.formatted(.dateTime.month(.abbreviated).day())
  }
}

/// A section's name in a panel, in small capitals: Recent, Coming up, Working now… The rail has
/// no room for the name and draws a hairline in its place.
struct SidebarCaption: View {
  let title: String
  init(_ title: String) { self.title = title }
  @Environment(\.palette) var p
  @Environment(\.sidebarRail) private var rail
  var body: some View {
    if rail {
      SidebarRailLine()
    } else {
      Text(title).font(UIStyle.font(11.5, weight: .medium)).foregroundStyle(p.faint)
        .lineLimit(1).padding(.horizontal, 10).frame(height: UIStyle.wide(22), alignment: .center)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader).accessibilityLabel(title)
    }
  }
}




/// A reminder or scheduled request coming up: a bell (repeat for one that repeats), its words
/// and when. A click opens Settings › Brok, which lists them all.
private struct SidebarReminderRow: View {
  let reminder: RelayReminder
  @State private var hovered = false
  @Environment(\.palette) var p
  var body: some View {
    let when = SidebarRemindersWhen.when(reminder.due)
    Button { RelayController.shared?.openSettings("Relay") } label: {
      HStack(spacing: 10) {
        InterfaceIcon(systemName: reminder.repeats == .none ? "bell" : "repeat", size: 13)
          .foregroundStyle(p.secondary).frame(width: 16)
        Text(reminder.text).font(UIStyle.font(13)).foregroundStyle(p.ink).lineLimit(1).truncationMode(.tail)
        Spacer(minLength: 4)
        Text(when).font(UIStyle.meta).foregroundStyle(p.secondary).lineLimit(1).fixedSize()
      }.padding(.leading, 10).padding(.trailing, 8).frame(height: UIStyle.sidebarRowHeight)
        .background(hovered ? p.hover : .clear, in: RoundedRectangle(cornerRadius: UIStyle.rowRadius))
        .contentShape(Rectangle())
    }.buttonStyle(.pressable).onHover { hovered = $0 }
      .help("\(reminder.text) · \(when) · Runs on this Mac while it is awake and Brok is open · Settings › Brok lists them all")
      .accessibilityLabel("\(reminder.action ? "Scheduled" : "Reminder"): \(reminder.text), \(when)")
  }
}
/// When a schedule comes due, in few words: “4:00 PM” today, “Tue 8:00 AM” this week, else “Nov 2”.
enum SidebarRemindersWhen {
  static func when(_ date: Date) -> String {
    let time = date.formatted(date: .omitted, time: .shortened)
    if Calendar.current.isDateInToday(date) { return time }
    if date.timeIntervalSinceNow < 6 * 86_400 { return date.formatted(.dateTime.weekday(.abbreviated)) + " " + time }
    return date.formatted(.dateTime.month(.abbreviated).day())
  }
}

/// A team in Brok's list: its pictures and name, on an ordinary row.
private struct TeamContactRow: View {
  @ObservedObject var relay: RelayOrchestrator
  let group: AssistantGroup
  /// Who is on the team, by name: the line under its name.
  private var members: String {
    let names = group.memberIDs.compactMap { id in relay.team.profiles.first { $0.id == id }?.name }
    return names.isEmpty ? "Team" : "Team · " + names.joined(separator: ", ")
  }
  var selection: Namespace.ID
  let selected: Bool
  /// An assistant dragged from the list is over this row and may join.
  var dropping = false
  let open: () -> Void
  @State private var hovered = false
  @Environment(\.palette) private var p
  @Environment(\.sidebarRail) private var rail
  var body: some View {
    Button(action: open) {
      if rail {
        TeamFaceStack(relay: relay, group: group, size: AssistantMetrics.railFace * 0.62, ground: selected ? p.selected : p.sidebar, limit: 2, counts: false)
          .frame(width: AssistantMetrics.railTile.width, height: AssistantMetrics.railTile.height)
      } else {
        HStack(spacing: 12) {
          TeamFaceStack(relay: relay, group: group, size: AssistantMetrics.contactFace * 0.62, ground: selected ? p.selected : p.sidebar, limit: 2, counts: false)
            .frame(width: AssistantMetrics.contactFace, height: AssistantMetrics.contactFace)
          VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: group.name).font(UIStyle.font(13.5)).foregroundStyle(p.ink).lineLimit(1).truncationMode(.tail)
            Text(verbatim: members).font(UIStyle.font(12)).foregroundStyle(p.secondary).lineLimit(1).truncationMode(.tail)
          }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.horizontal, 10)
      }
    }
    .buttonStyle(AssistantListRowStyle(selected: selected, hovered: hovered || dropping, selection: selection, fitsContent: rail,
                                       rowHeight: AssistantMetrics.contactRowHeight))
    .sidebarRailCentred(rail)
    .help(rail ? group.name : "")
    .background {
      GeometryReader { geometry in
        Color.clear.preference(key: AssistantRowFrameKey.self,
                               value: ["team:\(group.id)": geometry.frame(in: .named(AssistantDragController.space))])
      }
    }
    .onHover { hovered = $0 }
    .accessibilityLabel(group.name)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

/// Brok's two actions on the sidebar's title bar, drawn like the hide-sidebar toggle beside the
/// lights (bare 14-point glyphs on the hover plate): Search, which opens the Search palette
/// (`SearchPaletteCenter`), and New Brok, which opens the New Brok dialog.
struct SidebarBrokActions: View {
  @ObservedObject var browser: BrowserModel
  @ObservedObject var agent: AgentModel
  @Environment(\.palette) var p
  var body: some View {
    HStack(spacing: 2) {
      Button { SearchPaletteCenter.shared.open = true } label: { glyph("magnifyingglass") }
        .buttonStyle(GhostChromeStyle()).help("Search · ⌘K").accessibilityLabel("Search")
      Button {
        NotificationCenter.default.post(name: AssistantSidebarState.newAssistant, object: nil)
      } label: { glyph("plus") }
        .buttonStyle(GhostChromeStyle()).help("New Brok · ⌃⌘N").accessibilityLabel("New Brok")
    }
  }
  private func glyph(_ symbol: String) -> some View {
    // The glass draws heavier than the plus at the same size: a point smaller evens them.
    InterfaceIcon(systemName: symbol, size: symbol == "magnifyingglass" ? 13 : 14).foregroundStyle(p.ink.opacity(0.85))
  }
}

/// Brok, the person's own assistant, at the top of its list, drawn as a row of the assistant
/// list: the drawn hologram mark (its orbits turn while it works), a status dot and its name. Words
/// appear only for a state nothing else shows (Paused); help and VoiceOver always say the state.
/// The live hologram is the picture at the top of its chat (`BrokChatTop`). Its right-click menu adds the row menu's items (Mark as unread, Copy
/// chat, Choose AI app…, Settings…, Rename…), a row's unread mark lights the dot at its end,
/// VoiceOver's Open details opens its details card, and it takes the same drops as an assistant
/// row (AssistantDrop).
private struct BrokContactRow: View {
  @ObservedObject var relay: RelayOrchestrator
  @ObservedObject var browser: BrowserModel
  @ObservedObject var agent: AgentModel
  var selection: Namespace.ID
  @ObservedObject private var surface = BrokSurface.main.placement
  @ObservedObject private var network = NetworkMonitor.shared
  @ObservedObject private var rowState = AssistantRowState.shared
  @ObservedObject private var board = AssistantSidebarState.shared
  @State private var hovered = false
  @Environment(\.palette) var p
  @Environment(\.sidebarRail) private var rail
  private var choosing: Binding<Bool> {
    Binding(
      get: { board.choosingApp != nil && board.choosingApp == relay.team.main?.id },
      set: { open in if !open, board.choosingApp == relay.team.main?.id { board.choosingApp = nil } })
  }
  var body: some View {
    let status = BrokSurface.status(relay: relay, agent: agent, hub: agent.hub, online: network.online, unread: BrokSurface.main.unread)
    let main: RelayProfile? = relay.team.main
    // A row's unread mark (Mark as unread, or a reply that landed while its chat was away).
    let marked: Bool = main.map { rowState.unread.contains($0.id) } ?? false
    let showing = browser.section == ShellSection.brok && surface.view == .chat && relay.team.activeID == relay.team.main?.id
      && relay.activeTeamID == nil
    let name = relay.team.main?.name ?? RelayTeam.mainName
    // The rail draws the face alone, at the faces' size; the list centres a large one over its name.
    let face: CGFloat = rail ? AssistantMetrics.railFace : AssistantMetrics.heroFace
    let dotSide: CGFloat = max(8, face * 0.2)
    let mark = MainBotAvatar(relay: relay, board: browser.agentTabs, status: status, size: face)
      .overlay(alignment: .bottomTrailing) {
        if let dot = faceDot(status, unread: marked) {
          Circle().fill(dot).frame(width: dotSide, height: dotSide)
            .padding(2).background(showing ? p.selected : p.sidebar, in: Circle())
            .offset(x: -face * 0.02, y: -face * 0.02)
        }
      }
    Button { SidebarPlaces.show(.brok, browser: browser) } label: {
      if rail {
        mark.frame(width: AssistantMetrics.railTile.width, height: AssistantMetrics.railTile.height)
      } else {
        VStack(spacing: 8) {
          mark.background {
            Circle().fill(showing ? p.selected : hovered ? p.hover : .clear)
              .padding(-6)
          }
          HStack(spacing: 6) {
            Text(name).font(UIStyle.font(13.5)).foregroundStyle(p.ink).lineLimit(1).truncationMode(.tail)
            if status == .paused {
              Text(status.words).font(UIStyle.font(11)).foregroundStyle(p.secondary).lineLimit(1)
            }
          }
        }
        .frame(maxWidth: .infinity).padding(.top, 10).padding(.bottom, 12)
      }
    }
    .modifier(MainBotButtonStyle(rail: rail, selected: showing, hovered: hovered, selection: selection))
    .sidebarRailCentred(rail)
    .padding(.bottom, rail ? 0 : 8)
    .onHover { hovered = $0 }
      .help("\(name) · \(status.spoken)").accessibilityLabel(name)
      .accessibilityValue(marked && status != .unread ? "\(status.spoken), unread" : status.spoken)
      .accessibilityAddTraits(showing ? .isSelected : [])
      .accessibilityAction(named: "Open details") { if let id = relay.team.main?.id { AssistantInspector.shared.show(id) } }
      .contextMenu {
        BrokRowMenuItems(name: name)
        if let main {
          Divider()
          AssistantRowMenuNative(items: rowItems(main))
        }
      }
      .popover(isPresented: choosing, arrowEdge: .trailing) {
        if let main { AssistantAppPicker(relay: relay, profile: main) { board.choosingApp = nil }.environment(\.palette, p) }
      }
      .modifier(MainAssistantDrop(id: main?.id))
  }
  /// The row menu's items for the main assistant, without Pin: this row always leads the list.
  /// Rename… opens its details on the right, where its name is.
  private func rowItems(_ main: RelayProfile) -> [BrokMenuItem] {
    let id: String = main.id
    return AssistantRowMenu.items(relay: relay, profile: main) { AssistantInspector.shared.show(id, tab: .details) }
      .filter { $0.title != "Pin" && $0.title != "Unpin" } + AssistantRowMenu.brokItems(relay: relay)
  }
  /// Green while it works, amber while it needs you, the accent while it is ready or has an
  /// unread reply; none while it cannot think yet.
  private func faceDot(_ status: BrokStatus, unread: Bool) -> Color? {
    if status.spins { return p.success }
    if status == .needsYou { return p.warning }
    if status == .unread || unread || status == .ready { return p.accent }
    return nil
  }
}

/// The main assistant's drops on Brok's row: files, a link, text or a tab open its chat with
/// them, as on every assistant row (AssistantDrop, key "main"); no hand-off, since it is Brok.
private struct MainAssistantDrop: ViewModifier {
  let id: String?
  @ViewBuilder func body(content: Content) -> some View {
    if let id {
      content.modifier(AssistantDropModifier(key: "main", target: .assistant(id, team: nil)))
    } else {
      content
    }
  }
}

/// A team contact's right-click menu: open its chat, rename, add an assistant, its lead,
/// Duplicate, Export and Delete. (Team headers left the assistant list; teams show as contacts.)
struct TeamMenuItems: View {
  @ObservedObject var relay: RelayOrchestrator
  let group: AssistantGroup
  var rename: () -> Void
  var body: some View {
    Button("Open Team Chat") { relay.openTeam(group.id) }
    Button("Rename…", action: rename)
    Menu("Add Assistant") {
      ForEach(relay.team.profiles.filter { !group.memberIDs.contains($0.id) }) { profile in
        Button(profile.name) { relay.addToTeam(profile.id, group.id) }
      }
      Divider()
      Button("New Brok…") { NotificationCenter.default.post(name: AssistantSidebarState.newAssistant, object: nil) }
    }
    Menu("Lead") {
      ForEach(group.memberIDs, id: \.self) { id in
        Toggle(relay.profileName(id), isOn: Binding(get: { group.leadID == id }, set: { if $0 { relay.setLead(id, of: group.id) } }))
      }
      Divider()
      Toggle("No Lead", isOn: Binding(get: { group.leadID == nil }, set: { if $0 { relay.setLead(nil, of: group.id) } }))
    }
    Button("Duplicate Team…") { TeamSheets.shared.present(.newTeam(.duplicate(group.id))) }
    Button("Export Team…") { relay.exportTeam(group.id) }
    Divider()
    Button("Delete Team…", role: .destructive) { AssistantConfirm.deleteTeam(relay, group) }
  }

  @BrokMenuBuilder static func brokItems(
    relay: RelayOrchestrator, group: AssistantGroup, rename: @escaping () -> Void
  ) -> [BrokMenuItem] {
    let candidates = relay.team.profiles.filter { !group.memberIDs.contains($0.id) }
    BrokMenuItem.action("Open Team Chat") { relay.openTeam(group.id) }
    BrokMenuItem.action("Rename…") { rename() }
    BrokMenuItem.submenu("Add Assistant") {
      for profile in candidates {
        BrokMenuItem.action(profile.name) { relay.addToTeam(profile.id, group.id) }
      }
      if !candidates.isEmpty { BrokMenuItem.divider }
      BrokMenuItem.action("New Brok…") {
        NotificationCenter.default.post(name: AssistantSidebarState.newAssistant, object: nil)
      }
    }
    BrokMenuItem.submenu("Lead") {
      for id in group.memberIDs {
        BrokMenuItem.action(relay.profileName(id), checked: group.leadID == id) {
          relay.setLead(id, of: group.id)
        }
      }
      BrokMenuItem.divider
      BrokMenuItem.action("No Lead", checked: group.leadID == nil) {
        relay.setLead(nil, of: group.id)
      }
    }
    BrokMenuItem.action("Duplicate Team…") { TeamSheets.shared.present(.newTeam(.duplicate(group.id))) }
    BrokMenuItem.action("Export Team…") { relay.exportTeam(group.id) }
    BrokMenuItem.divider
    BrokMenuItem.action("Delete Team…", destructive: true) { AssistantConfirm.deleteTeam(relay, group) }
  }
}

/// The main bot's button: the rail's tile keeps the list's selection plate; the hero draws its own
/// halo behind the face, so it sits bare at the top of the list.
private struct MainBotButtonStyle: ViewModifier {
  let rail: Bool
  let selected: Bool
  let hovered: Bool
  var selection: Namespace.ID
  func body(content: Content) -> some View {
    if rail {
      content.buttonStyle(AssistantListRowStyle(selected: selected, hovered: hovered, selection: selection, fitsContent: true))
    } else {
      content.buttonStyle(.plain)
    }
  }
}

/// Babbage at the head of the sidebar: its mood from the main bot's state, and the newspaper
/// while its turn works in a web page (a working agent tab of its own, or a step on the web).
private struct MainBotAvatar: View {
  @ObservedObject var relay: RelayOrchestrator
  @ObservedObject var board: AgentTabBoard
  let status: BrokStatus
  let size: CGFloat
  private var browsing: Bool {
    let main: String? = relay.team.main?.id
    let onPage: Bool = board.entries.contains { entry in
      board.isWorking(entry.id) && (board.runs[entry.taskID]?.assistant ?? main) == main
    }
    if onPage { return true }
    guard let main, let phase = relay.assistantPhase(main, hub: relay.agent.hub)?.lowercased() else { return false }
    return ["page", "web", "site", "search", "brows", "reading", "news"].contains { phase.contains($0) }
  }
  var body: some View {
    BabbageAvatar(size: size, mood: BabbageMood.of(status, browsing: browsing))
  }
}
