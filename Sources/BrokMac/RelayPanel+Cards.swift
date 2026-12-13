import AVFoundation
import AppKit
import Combine
import BrokKit
import Speech
import SwiftUI
import UniformTypeIdentifiers

// Cards in Brok's chat: the contact header, a hand-off's menu, the brief's “Waiting on you”, the
// call view, and the note under a reminder Brok just set.
/// The top of Brok's chat, as at the top of a conversation with a contact: the hologram mark
/// (another assistant's mark), the name and when you last talked. With the live
/// hologram above the chat, only the name and time show.
struct BrokChatContactHeader: View {
  let profile: RelayProfile?
  /// Nil when the chat's top already says who this is.
  let name: String?
  let orb: Bool
  let size: CGFloat
  @Environment(\.palette) var p
  var body: some View {
    VStack(spacing: 6) {
      if orb {
        if profile == nil || profile?.id == RelayTeam.mainID {
          BrokHologramMark(size: size)
        } else {
          AssistantMark(profile: profile, size: size * 0.6).frame(width: size, height: size)
        }
      }
      if let name {
        Text(name).font(UIStyle.font(13, weight: .medium)).foregroundStyle(p.ink).lineLimit(1)
      }
    }.frame(maxWidth: .infinity).padding(.top, orb ? 8 : 0).padding(.bottom, 6)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(name.map { "Chat with \($0)" } ?? "Chat")
  }
}

/// "Ask Writer to Continue" on a message (each assistant that shares a team; more than four go
/// into "Ask to Continue ›"), then "Hand Off To ›" with the full list; either hands the
/// message's words to that assistant at once. The message can also be dragged onto
/// an assistant's row in the sidebar (MessageDrag).
struct HandoffMessageMenu: ViewModifier {
  /// The message's id (what a drag carries) and its words (what the card starts with).
  let id: String
  let text: String
  let targets: [(id: String, name: String)]
  let handOff: ((String, String) -> Void)?
  func body(content: Content) -> some View {
    if let handOff, !targets.isEmpty, !text.isEmpty {
      content
        .contextMenu {
          if targets.count <= 4 {
            ForEach(targets, id: \.id) { target in
              Button("Ask \(target.name) to Continue") { handOff(target.id, text) }
            }
          } else {
            Menu("Ask to Continue") {
              ForEach(targets, id: \.id) { target in Button(target.name) { handOff(target.id, text) } }
            }
          }
          Menu("Hand Off To") {
            ForEach(targets, id: \.id) { target in Button(target.name) { handOff(target.id, text) } }
          }
        }
        .onDrag { MessageDrag.provider(id: id) }
        .accessibilityAction(named: "Hand off") { handOff(targets[0].id, text) }
    } else {
      content
    }
  }
}

/// The brief's “Waiting on you”, read only: one line per card open when the brief began, and no
/// card at all when none was. Go to card scrolls Brok's chat to a card still open; one answered
/// since reads Answered. Nothing here answers a card; that stays on the card itself.
struct BrokBriefWaitingCard: View {
  let items: [RelayBriefing.Waiting]
  let open: Set<UUID>
  let goTo: ((UUID) -> Void)?
  let p: Palette
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(RelayBriefing.waitingTitle).font(UIStyle.metaStrong).foregroundStyle(p.ink)
      ForEach(Array(items.enumerated()), id: \.offset) { _, item in
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text(item.line).font(UIStyle.meta).foregroundStyle(p.secondary).fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: 0)
          if let id = item.cardID, open.contains(id), let goTo {
            // The font sits on the label: QuietButton sets its own on the label, which would win.
            Button { goTo(id) } label: {
              Text("Go to card").font(UIStyle.metaStrong).foregroundStyle(p.accent)
            }.buttonStyle(QuietButton()).fixedSize()
              .help("Show this card in the chat").accessibilityLabel("Go to card: \(item.line)")
          } else {
            Text("Answered").font(UIStyle.meta).foregroundStyle(p.faint)
          }
        }
      }
    }.padding(.horizontal, 12).padding(.vertical, 8)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(p.track, in: RoundedRectangle(cornerRadius: UIStyle.panelRadius))
      .accessibilityElement(children: .contain)
      .accessibilityLabel(RelayBriefing.waitingTitle)
  }
}

/// Call mode: one big press-and-hold button. Pressing ends whatever is being spoken, the mic
/// opens, and the release sends; the reply is read aloud. Half-duplex on purpose — the
/// microphone is never open while Relay speaks, since a raw AVAudioEngine has no echo
/// cancellation. The current approval card stays above the button, answered by click or voice.
struct CallView: View {
  @ObservedObject var controller: RelayController
  @ObservedObject var relay: RelayOrchestrator
  let p: Palette
  @State var holding = false
  @GateStorage(RelayController.voiceAnswersKey) private var voiceAnswers = false
  var body: some View {
    VStack(spacing: 10) {
      if let card = relay.approvals.first {
        VStack(alignment: .leading, spacing: 6) {
          ApprovalCardSlot(approval: card, relay: relay, controller: controller, p: p)
            .id(card.id)
          Text(voiceLine(card)).font(UIStyle.meta).foregroundStyle(p.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(voiceLine(card))
        }.padding(.horizontal, 12)
      }
      Text(status).font(UIStyle.meta).foregroundStyle(p.secondary)
        .accessibilityLabel("Call status: \(status)")
      Circle()
        .fill(holding ? p.danger : p.accent)
        .frame(width: 74, height: 74)
        .overlay(InterfaceIcon(systemName: holding ? "mic.fill" : relay.working ? "ellipsis" : "phone.fill", size: 26).foregroundStyle(p.onSolid))
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 0)
          .onChanged { _ in if !holding { holding = true; controller.callPressed() } }
          .onEnded { _ in if holding { holding = false; controller.callReleased() } })
        .help("Hold to talk")
        .accessibilityLabel(holding ? "Listening. Release to send" : "Hold to talk")
        .accessibilityAddTraits(.isButton)
      if !controller.heard.isEmpty {
        Text(controller.heard).font(UIStyle.meta).foregroundStyle(p.ink).lineLimit(2)
      }
    }.padding(.vertical, 12).frame(maxWidth: .infinity)
      .accessibilityElement(children: .contain)
  }
  private var status: String {
    if holding || controller.dictation.recording { return "Listening… release to send" }
    if controller.speaking { return "Brok is speaking. Hold to talk" }
    if relay.working { return "Working…" }
    return "Hold to talk"
  }
  /// How the card on screen can be answered by voice: allow only for a voice-eligible step with
  /// voice answers on, after a read-back; decline always.
  private func voiceLine(_ card: RelayOrchestrator.Approval) -> String {
    if controller.voiceReadBack == card.id { return "Say yes to allow it (hold to talk). Anything else leaves it waiting." }
    return CallVoice.allowable(card.effect, enabled: voiceAnswers)
      ? "Say allow or decline (hold to talk)"
      : "Say decline (hold to talk). Allowing this one needs a click."
  }
}

/// The line under a reminder Brok just set: how it behaves while Brok is closed, with the
/// one button that changes that. It follows the chat it belongs to and goes with the next
/// message or New chat.
struct ReminderNoticeCard: View {
  let notice: RelayOrchestrator.ReminderNotice
  @ObservedObject var relay: RelayOrchestrator
  let p: Palette
  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      InterfaceIcon(systemName: icon, size: 13).foregroundStyle(p.secondary).padding(.top, 2)
      VStack(alignment: .leading, spacing: 8) {
        Text(text).font(UIStyle.meta).foregroundStyle(p.ink).fixedSize(horizontal: false, vertical: true)
        if let button {
          // Quiet, so an approval below stays the strongest call to action.
          Button(button) { act() }.buttonStyle(.bordered).controlSize(.small)
        }
      }
      Spacer(minLength: 0)
      Button { relay.reminderNotice = nil } label: {
        InterfaceIcon(systemName: "xmark", size: 10).foregroundStyle(p.secondary).frame(width: 20, height: 20)
          .contentShape(Rectangle())
      }.buttonStyle(AssistantPressStyle()).help("Dismiss").accessibilityLabel("Dismiss")
    }
    .padding(12)
    .background(p.card, in: RoundedRectangle(cornerRadius: UIStyle.panelRadius))
    .accessibilityElement(children: .contain)
  }
  private var icon: String {
    switch notice {
    case .allowNotifications, .notificationsOff: return "bell"
    case .keepRunning, .keptInMenuBar: return "clock"
    }
  }
  private var text: String {
    switch notice {
    case .allowNotifications: return "Brok reminds you with a notification, even when Brok is closed."
    case .notificationsOff: return "Notifications are off for Brok, so this reminder only shows in Brok."
    case .keepRunning(let when):
      return "Brok must be running \(when) to do this. If it is closed then, it tells you it missed it."
    case .keptInMenuBar: return "Brok stays in the menu bar. Turn this off in Settings › Assistants › Ask from any app."
    }
  }
  private var button: String? {
    switch notice {
    case .allowNotifications: return "Allow notifications"
    case .notificationsOff: return "Open System Settings"
    case .keepRunning: return "Keep Brok in the menu bar"
    case .keptInMenuBar: return nil
    }
  }
  private func act() {
    switch notice {
    case .allowNotifications:
      TaskNotifications.shared.requestAuthorization()
      relay.reminderNotice = nil
    case .notificationsOff:
      if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
        NSWorkspace.shared.open(url)
      }
      relay.reminderNotice = nil
    case .keepRunning: relay.keepInMenuBar()
    case .keptInMenuBar: break
    }
  }
}
