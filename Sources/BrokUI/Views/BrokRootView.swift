import SwiftUI

public struct BrokRootView: View {
  @Bindable public var state: BrokAppState
  @Environment(\.colorScheme) private var systemScheme

  public init(state: BrokAppState) {
    self.state = state
  }

  private var palette: ThemePalette {
    ThemePalette.resolve(state.appearancePreference, systemScheme: systemScheme)
  }

  public var body: some View {
    NavigationSplitView {
      List(SidebarSection.allCases, selection: Binding(
        get: { state.selectedSection },
        set: { if let next = $0 { state.selectedSection = next } }
      )) { section in
        Label(section.title, systemImage: section.systemImage)
          .tag(section)
      }
      .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 260)
      .background(palette.sidebar)
    } detail: {
      detailView
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.canvas)
    }
    .preferredColorScheme(preferredColorScheme)
    .sheet(isPresented: $state.showOnboarding) {
      OnboardingView(state: state)
        .frame(minWidth: 560, minHeight: 460)
    }
    .task {
      state.startListening()
      await state.refreshWorkspace()
      await state.refreshMemory()
      await state.refreshUsage()
    }
  }

  private var preferredColorScheme: ColorScheme? {
    switch state.appearancePreference {
    case .system: return nil
    case .dark: return .dark
    case .light: return .light
    }
  }

  @ViewBuilder
  private var detailView: some View {
    switch state.selectedSection {
    case .today:
      TodayView(state: state, palette: palette)
    case .chat:
      BrokChatView(state: state, palette: palette)
    case .agents:
      AgentsAndTeamsView(state: state, palette: palette)
    case .swarm:
      SwarmBoardView(state: state, palette: palette)
    case .automations:
      AutomationsView(state: state, palette: palette)
    case .apps:
      AppsAndVaultView(state: state, palette: palette)
    case .memory:
      MemoryAndSkillsView(state: state, palette: palette)
    case .usage:
      UsageDashboardView(state: state, palette: palette)
    case .settings:
      SettingsView(state: state, palette: palette)
    }
  }
}
