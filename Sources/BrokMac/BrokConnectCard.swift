import BrokKit
import SwiftUI

/// Brok's empty chat with nothing to think with yet: what Brok needs, and the one-click ways to
/// get there. Brok Native (a provider key or a local model) comes first; OpenCode and Antigravity
/// are under Other engines. Full: centred under the title, as the examples are; beside: flush left.
struct BrokConnectCard: View {
  let full: Bool
  @Environment(\.palette) private var p
  @State private var finding = false
  var body: some View {
    VStack(alignment: full ? .center : .leading, spacing: 10) {
      Text("Connect a model to get started").font(UIStyle.font(16, weight: .medium)).accessibilityAddTraits(.isHeader)
      Text("Brok thinks with your own provider key (Anthropic, OpenAI, xAI Grok, Gemini, OpenRouter and more) or a local model through Ollama or LM Studio. It takes a few seconds.")
        .font(UIStyle.meta).foregroundStyle(p.secondary).fixedSize(horizontal: false, vertical: true)
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 8) { buttons }
        VStack(alignment: full ? .center : .leading, spacing: 8) { buttons }
      }.padding(.top, 4)
      Button { BrokConnect.shared.showOtherApps() } label: {
        Text("Other engines…").font(UIStyle.meta).foregroundStyle(p.accent)
      }.buttonStyle(.pressable).fixedSize()
        .help("OpenCode and Antigravity coding engines")
      Text("Keys stay in your Mac's Keychain and never enter a prompt. Brok sends requests straight to the provider.")
        .font(UIStyle.meta).foregroundStyle(p.secondary).fixedSize(horizontal: false, vertical: true)
    }.multilineTextAlignment(full ? .center : .leading)
      .frame(maxWidth: full ? 520 : nil).frame(maxWidth: full ? .infinity : nil)
      .padding(.vertical, 16)
      .accessibilityElement(children: .contain)
  }
  @ViewBuilder private var buttons: some View {
    Button { BrokConnect.shared.start(.brok) } label: {
      HStack(spacing: 6) {
        InterfaceIcon(systemName: "key", size: 12).accessibilityHidden(true)
        Text("Connect a provider key")
      }
    }
      .buttonStyle(PrimaryButton()).fixedSize()
      .help("Paste an API key; Brok Native runs it in-process")
    Button {
      finding = true
      Task {
        await ProviderStore.shared.probeLocal(connect: true)
        finding = false
      }
    } label: {
      HStack(spacing: 6) {
        InterfaceIcon(systemName: "desktopcomputer", size: 12).accessibilityHidden(true)
        Text(finding ? "Looking…" : "Use a local model")
      }.font(UIStyle.font(12, weight: .medium)).padding(.horizontal, 6).padding(.vertical, 2)
    }.buttonStyle(QuietButton()).disabled(finding)
      .overlay(RoundedRectangle(cornerRadius: UIStyle.controlRadius).strokeBorder(p.borderStrong, lineWidth: UIStyle.hairline))
      .fixedSize()
      .help("Connect Ollama, LM Studio, llama.cpp or vLLM running on this Mac")
  }
}

/// Messages Brok holds (F10, F12): your bubble with its chip (“Waiting to send”, or “Sends when
/// you are back online”; “Not sent” once it is too old to send by itself), then Brok's own
/// line: why it waits, or, written more than 30 minutes ago, “You asked this earlier” with Send
/// now and Discard. After a held message goes, the line says so once. The orchestrator wakes the
/// view once when a message turns 30 minutes old (no clock runs). A turn the AI app's usage limit
/// stopped shows in its own chat only, with “<App>'s limit resets at 14:20. Brok will continue
/// then.” (or no time, when the app named none) and Continue now, Use another AI app… and Cancel.
struct BrokHeldRows: View {
  @ObservedObject var relay: RelayOrchestrator
  @ObservedObject private var network = NetworkMonitor.shared
  @ObservedObject private var agent: AgentModel
  /// A Connect that installs or signs in an app holds messages until it finishes, so the row
  /// reads “Waiting to send” until the message really goes (`AgentModel.canThink`).
  @ObservedObject private var connect = BrokConnect.shared
  @Environment(\.palette) private var p
  init(relay: RelayOrchestrator) {
    self.relay = relay
    agent = relay.agent
  }
  var body: some View {
    let connected = BrokSurface.connected(agent) && !BrokChatSetup.shared.requiresChoice(relay)
    let online = BrokSurface.online(network.online)
    ForEach(relay.heldHere) { item in
      let next = HeldMessage.next(item.message, connected: connected, online: online, now: Date())
      HStack {
        Spacer(minLength: 80)
        VStack(alignment: .trailing, spacing: 4) {
          Text(item.message.text).textSelection(.enabled).padding(.horizontal, 12).padding(.vertical, 8)
            .background(p.bubble, in: RoundedRectangle(cornerRadius: UIStyle.bubbleRadius))
          // What happens next: it waits (and why), or, written long ago, it was not sent.
          HStack(spacing: 5) {
            InterfaceIcon(systemName: next == .stale ? "xmark.circle" : item.message.reason == .offline ? "wifi.slash" : "clock", size: 10)
            Text(HeldMessage.chip(next)).font(UIStyle.meta).lineLimit(1)
          }.foregroundStyle(p.secondary).padding(.horizontal, 8).frame(height: 22)
            .overlay(Capsule().strokeBorder(p.line))
            .accessibilityElement(children: .combine)
        }
      }
      systemLine(item, next: next)
    }
    if let notice = relay.heldNotice {
      Text(notice).font(UIStyle.meta).foregroundStyle(p.secondary).fixedSize(horizontal: false, vertical: true)
    }
  }
  /// Connect, as the header's connect pill offers it: a choice, never an install by itself.
  private func connectMenu(label: String, help: String) -> some View {
    BrokMenuButton("\(label). \(help)", help: help) {
      let menu = BrokConnect.menuChoices
      return menu.here.map { choice in
        BrokMenuItem.action(BrokConnect.nextStep(choice).map { "\(choice.name) · \($0)" } ?? choice.name) {
          BrokConnect.shared.start(choice.driver)
        }
      } + menu.other.map { choice in
        BrokMenuItem.action(BrokConnect.nextStep(choice).map { "\(choice.name) · \($0)" } ?? choice.name) {
          BrokConnect.shared.start(choice.driver)
        }
      } + [
        .divider,
        .action("Other Engines…") { BrokConnect.shared.showOtherApps() },
      ]
    } label: {
      Text(label).font(UIStyle.metaStrong).foregroundStyle(p.accent)
    }
  }
  /// Brok's own words, not a model's: a quiet line with the petal. Its actions follow the words
  /// on the same line when it fits; otherwise they sit on a line of their own under them.
  @ViewBuilder private func systemLine(_ item: RelayOrchestrator.Held, next: HeldMessage.Next) -> some View {
    switch next {
    case .stale:
      systemLine(HeldMessage.staleLine(item.message.text)) {
        action("Send now", help: "Ask Brok this now") { relay.sendHeld(item.id) }
        Text("·").font(UIStyle.meta).foregroundStyle(p.secondary).accessibilityHidden(true)
        action("Discard", help: "Do not send this") { relay.discardHeld(item.id) }
      }
    case .wait(.usageLimit):
      // The app and the time come from the app's own answer (UsageLimit), never a guess.
      systemLine(UsageLimit.line(app: relay.limitApp(item), resetsAt: item.message.resetsAt, waits: item.waits,
                                 again: item.retried, now: Date())) {
        action("Continue now", help: "Send this again now") { relay.continueHeld(item.id) }
        Text("·").font(UIStyle.meta).foregroundStyle(p.secondary).accessibilityHidden(true)
        if relay.elsewhereOffered[item.id] == "" {
          // Nothing else can answer: connecting one moves this message to it (`releaseHeld`).
          connectMenu(label: "Connect another model", help: "Connect another model or engine to continue now")
        } else {
          action("Use another model…", help: "Continue on another AI app. A move that could cost you asks first") {
            relay.continueElsewhere(item.id, byPerson: true)
          }
        }
        Text("·").font(UIStyle.meta).foregroundStyle(p.secondary).accessibilityHidden(true)
        action("Cancel", help: "Do not send this") { relay.discardHeld(item.id) }
      }
    case .wait(let reason):
      // Connect is a choice, as the header's connect pill is: never an install by itself.
      systemLine(HeldMessage.waitingLine(reason)) {
        if reason == .noAI {
          connectMenu(label: "Connect", help: "Choose a model or engine to connect")
        }
      }
    case .send:
      systemLine(HeldMessage.sendingLine(item.message.reason)) { EmptyView() }
    }
  }
  private func systemLine<Actions: View>(_ words: String, @ViewBuilder actions: () -> Actions) -> some View {
    let actions = actions()
    let text = Text(words).font(UIStyle.meta).foregroundStyle(p.ink)
    return ViewThatFits(in: .horizontal) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        BrokMark(size: 11).accessibilityHidden(true)
        text.fixedSize()
        actions
        Spacer(minLength: 0)
      }
      VStack(alignment: .leading, spacing: 2) {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          BrokMark(size: 11).accessibilityHidden(true)
          text.fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: 0)
        }
        HStack(spacing: 8) { actions }.padding(.leading, 19)
      }
    }.padding(.vertical, 2)
      .accessibilityElement(children: .contain)
  }
  private func action(_ title: String, help: String, _ run: @escaping () -> Void) -> some View {
    Button(action: run) { Text(title).font(UIStyle.metaStrong).foregroundStyle(p.accent) }
      .buttonStyle(QuietButton()).fixedSize().help(help)
  }
}
