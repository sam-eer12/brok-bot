import SwiftUI

/// Serein-inspired window shell for Brok Bot:
/// outer sidebar wall (`palette.sidebar`) + collapsible rail + inset rounded content card
/// (`UIStyle.contentRadius = 10`, `UIStyle.chromeInset = 8`, 0.5pt hairline edge).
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
    HStack(spacing: 0) {
      if !state.sidebarCollapsed {
        wallSidebar
      }

      detailView
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.background)
        .clipShape(RoundedRectangle(cornerRadius: UIStyle.contentRadius))
        .overlay(
          RoundedRectangle(cornerRadius: UIStyle.contentRadius)
            .stroke(palette.hairline, lineWidth: 0.5)
        )
        .padding(.vertical, UIStyle.chromeInset)
        .padding(.trailing, UIStyle.chromeInset)
        .padding(.leading, state.sidebarCollapsed ? UIStyle.chromeInset : 0)
    }
    .background(palette.sidebar)
    .preferredColorScheme(preferredColorScheme)
    .sheet(isPresented: $state.showOnboarding) {
      OnboardingView(state: state)
        .frame(minWidth: 560, minHeight: 460)
    }
    .task {
      await state.startHostServices()
      await state.refreshWorkspace()
      await state.refreshMemory()
      await state.refreshUsage()
    }
  }

  private var wallSidebar: some View {
    let width = state.sidebarRail ? UIStyle.sidebarRailWidth : UIStyle.sidebarUsual
    return VStack(spacing: 6) {
      // Compact top bar inside sidebar
      HStack(spacing: 6) {
        if !state.sidebarRail {
          BrokStageView(state: state.visualState, tint: .sky, size: 22)
          Text("Brok Bot")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(palette.ink)
          Spacer(minLength: 0)
        }
        Button {
          withAnimation(.snappy(duration: 0.2)) {
            state.sidebarRail.toggle()
          }
        } label: {
          Image(systemName: state.sidebarRail ? "sidebar.left" : "sidebar.squares.left")
            .font(.system(size: 12))
            .foregroundStyle(palette.secondary)
            .frame(width: 24, height: 24)
        }
        .buttonStyle(.plain)
        .help(state.sidebarRail ? "Expand sidebar" : "Collapse to rail")
      }
      .padding(.horizontal, 10)
      .padding(.top, 12)
      .padding(.bottom, 6)

      ScrollView {
        VStack(spacing: 2) {
          ForEach(SidebarSection.allCases.filter { $0 != .settings }) { section in
            sidebarRow(section)
          }
        }
        .padding(.horizontal, UIStyle.chromeInset)
      }

      Spacer(minLength: 0)

      // Serein-style UpdateButton pill whenever a new Brok Bot version is pending or ready
      if let pending = state.updateManager.state.pendingRelease {
        Button {
          Task {
            await state.updateManager.installAndRelaunch(activeTaskCount: state.workspace.activeTurnIDs.count)
          }
        } label: {
          HStack(spacing: 6) {
            Image(systemName: "arrow.down.circle.fill")
              .font(.system(size: 12))
            if !state.sidebarRail {
              Text(
                state.updateManager.state.isReadyToInstall
                  ? "Restart to update \(pending.version.description)"
                  : "Update to Brok \(pending.version.description)"
              )
              .font(.system(size: 12, weight: .medium))
              .lineLimit(1)
              Spacer(minLength: 0)
            }
          }
          .foregroundStyle(palette.onSolid)
          .padding(.horizontal, state.sidebarRail ? 8 : 10)
          .frame(height: 30)
          .background(palette.solid, in: RoundedRectangle(cornerRadius: UIStyle.rowRadius))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, UIStyle.chromeInset)
        .help("Install Brok Bot \(pending.version.description)")
      }

      sidebarRow(.settings)
        .padding(.horizontal, UIStyle.chromeInset)
        .padding(.bottom, 10)
    }
    .frame(width: width)
    .background(palette.sidebar)
  }

  private func sidebarRow(_ section: SidebarSection) -> some View {
    let selected = state.selectedSection == section
    return Button {
      state.selectedSection = section
    } label: {
      HStack(spacing: 10) {
        Image(systemName: section.systemImage)
          .font(.system(size: 13))
          .frame(width: 18)
        if !state.sidebarRail {
          Text(section.title)
            .font(.system(size: 13, weight: selected ? .medium : .regular))
            .lineLimit(1)
          Spacer(minLength: 0)
        }
      }
      .foregroundStyle(selected ? palette.ink : palette.secondary)
      .padding(.horizontal, 10)
      .frame(height: UIStyle.sidebarRowHeight)
      .frame(maxWidth: .infinity, alignment: state.sidebarRail ? .center : .leading)
      .background(
        selected ? palette.selected : .clear,
        in: RoundedRectangle(cornerRadius: UIStyle.rowRadius)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(section.title)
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
