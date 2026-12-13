import AVFoundation
import AppKit
import Combine
import BrokKit
import Speech
import SwiftUI
import UniformTypeIdentifiers

/// Compact strip above the composer surfacing active/recent relay swarm status and the
/// Agent Inbox (`NeedsYouQueueView`) toggle.
struct RelaySwarmStatusStrip: View {
  @ObservedObject var relay: RelayOrchestrator
  @Binding var showInbox: Bool
  @ObservedObject private var swarms = SwarmBoards.shared
  @ObservedObject private var externalStore = ExternalSessionStore.shared
  @Environment(\.palette) var p
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.brokReducedEffects) private var previewReducedEffects

  var reduceMotion: Bool { systemReduceMotion || previewReducedEffects }

  private var activeBoard: SwarmBoard? {
    let all = swarms.live.values
    return all.first(where: { $0.room == relay.threadID && !$0.finished })
      ?? all.first(where: { !$0.finished })
      ?? all.filter({ $0.room == relay.threadID }).sorted(by: { $0.version > $1.version }).first
  }

  private var waitingCount: Int {
    relay.approvals.count
      + relay.questionForms.count
      + relay.browser.takeoverCards.open.count
      + externalStore.sessions.filter { $0.state == .needsUser }.count
  }

  var body: some View {
    if activeBoard != nil || waitingCount > 0 || showInbox {
      HStack(spacing: 8) {
        if let board = activeBoard {
          Button {
            swarms.open = board.link
          } label: {
            HStack(spacing: 6) {
              ThinkingLoader(settled: board.finished, size: 11, color: board.finished ? p.success : p.accent)
              Text(verbatim: board.goal.isEmpty ? "Relay Swarm" : board.goal)
                .font(UIStyle.font(11.5, weight: .medium))
                .foregroundStyle(p.ink)
                .lineLimit(1)
              Text(verbatim: board.countLine)
                .font(AssistantType.meta)
                .foregroundStyle(p.secondary)
                .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(p.track, in: Capsule())
          }
          .buttonStyle(AssistantPressStyle())
          .help("Open swarm board")
        }

        Spacer(minLength: 4)

        Button {
          withAnimation(reduceMotion ? nil : AffectMotion.move) {
            showInbox.toggle()
          }
        } label: {
          HStack(spacing: 5) {
            if waitingCount > 0 {
              Circle()
                .fill(p.warning)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            }
            InterfaceIcon(systemName: showInbox ? "tray.full.fill" : "tray", size: 11)
              .foregroundStyle(showInbox ? p.accent : p.secondary)
            Text(waitingCount > 0 ? "Inbox · \(waitingCount)" : "Inbox")
              .font(UIStyle.font(11.5, weight: .medium))
              .foregroundStyle(showInbox ? p.accent : p.ink)
          }
          .padding(.horizontal, 8)
          .padding(.vertical, 4)
          .background(showInbox ? p.accent.opacity(0.12) : p.track, in: Capsule())
        }
        .buttonStyle(AssistantPressStyle())
        .help(showInbox ? "Hide Agent Inbox" : "Show Agent Inbox")
      }
      .padding(.horizontal, 16)
      .padding(.top, 6)
    }
  }
}
