import AppKit
import BrokKit
import SwiftUI

/// The Marketplace's On this Mac page (and its searches): the apps on this Mac (Mail and Messages
/// here, Calendar, Reminders, Contacts and Notes in NativeConnectionsRows), each with its own icon,
/// then Your files (reading the whole Mac and running commands). A row shows what Brok may do and
/// what macOS allows, its switch turns it on (after the privacy line) or off, and its chevron opens
/// its settings. Reading Messages is its own switch, with the conversations and days it covers.
/// Connected apps (Composio and servers by address) are on the Marketplace's Your apps page.
struct ConnectionSettings: View {
  @GateStorage(Connections.key(.mail)) private var mail = false
  @GateStorage(Connections.key(.messages)) private var messages = false
  @GateStorage(Connections.messagesReadKey) private var readMessages = false
  @GateStorage(MacFiles.wholeMacKey) private var readsWholeMac = true
  @GateStorage(LocalExecution.key) private var execution = LocalExecution.newInstallDefault.rawValue
  @GateStorage(Connections.daysKey) private var days = 7
  @GateStorage(Connections.scheduledKey(.mail)) private var mailScheduled = false
  @GateStorage(Connections.scheduledKey(.messages)) private var messagesScheduled = false
  @State private var chosen = Set(Connections.chosenChats())
  /// What macOS says about Automation for each app; missing while it cannot say (the app is closed).
  @State private var automation: [Connection: AutomationState] = [:]
  @State private var fullDisk = false
  @State private var chats: [MessagesStore.Chat] = []
  @State private var selfChats: [MessagesStore.Chat] = []
  @State private var bridgeChat = ""
  @State private var bridgeHandle = ""
  @State private var bridgeProblem: String?
  @State private var requestingMessagesAutomation = false
  @State private var messagesAutomationRevision = 0
  @ObservedObject private var gates = GateWatch.shared
  /// Bumped when the privacy alert is cancelled, so the switch the person flipped redraws as off.
  @State private var declined = 0
  @Environment(\.palette) var p

  var body: some View {
    VStack(alignment: .leading, spacing: 24) {
      VStack(alignment: .leading, spacing: 8) {
        VStack(spacing: 0) {
          row(.mail, on: mail, divider: false)
          row(.messages, on: messages)
          // Calendar, Reminders, Contacts and Notes (NativeConnection).
          NativeConnectionsRows()
        }.frame(maxWidth: .infinity, alignment: .leading).card(p)
      }
      wholeMac
    }
    .task(id: RefreshKey(mail: mail, messages: messages, reads: readMessages, chosen: chosen)) { await refresh() }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      Task { await refresh() }
    }
  }

  /// "On", "Off" or "Blocked by macOS". What the app may do is behind the chevron.
  private func status(_ connection: Connection, on: Bool) -> String {
    var blocked = false
    if case .denied = automation[connection] { blocked = true }
    return ConnectionStatusWords.words(isOn: on, blockedByMacOS: blocked)
  }
  private func tint(_ connection: Connection, on: Bool) -> Color? {
    guard on else { return nil }
    if case .denied = automation[connection] { return p.warning }
    return p.success
  }

  private func row(_ connection: Connection, on: Bool, divider: Bool = true) -> some View {
    SettingsListRow(
      name: connection.label, status: status(connection, on: on), statusTint: tint(connection, on: on),
      divider: divider, expandable: on
    ) {
      MacAppIcon(bundleID: connection.bundleID, fallback: connection == .mail ? "envelope" : "bubble.left")
    } trailing: {
      // On asks first (the privacy line); off applies at once.
      SettingsRowSwitch(label: "Use \(connection.label)", isOn: Binding(
        get: { on }, set: { wanted in if wanted { turnOn(connection) } else { turn(connection, false) } }))
    } live: {
      EmptyView()
    } details: {
      Text(connection.allowed).role(.meta).fixedSize(horizontal: false, vertical: true)
      permission(connection)
      Toggle("Scheduled tasks may use this", isOn: connection == .mail ? $mailScheduled : $messagesScheduled)
        .accessibilityLabel("Scheduled tasks may use \(connection.label)")
      SettingsNote(connection == .mail
        ? "Off by default. When on, schedules and alerts may search and read Mail, and save at most one draft per thread in a run. They never send, move or delete. Webhooks never use Mail."
        : "Off by default. When on, schedules and alerts may read the conversations you chose below. They never send. Webhooks never use Messages.")
      if connection == .messages {
        reading
        Divider()
        messagesBridge
      }
    }
    .id("\(connection.rawValue)-\(declined)")
  }

  /// The Automation line for the app, with the way to fix a denial.
  @ViewBuilder private func permission(_ connection: Connection) -> some View {
    let app = connection.app
    switch automation[connection] {
    case .allowed:
      Text("macOS lets Brok control \(app).").role(.meta).foregroundStyle(p.success)
    case .denied:
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        InterfaceIcon(systemName: "exclamationmark.triangle", size: 12).foregroundStyle(p.warning)
        Text("macOS is not letting Brok control \(app). Turn on \(app) under Brok in Privacy & Security › Automation.")
          .role(.meta).fixedSize(horizontal: false, vertical: true)
        Spacer()
        Button("Open System Settings") { MacAccess.openSettings(.automation) }.buttonStyle(QuietButton())
      }.accessibilityElement(children: .combine)
    case .undetermined:
      Text("macOS asks whether Brok may control \(app) the first time Brok uses it.").role(.meta)
    case nil:
      Text("macOS says whether Brok may control \(app) only while \(app) is open.").role(.meta)
    }
  }

  /// "Let Brok read my whole Mac" (`MacFiles`): Brok's own read-only file tools.
  @ViewBuilder private var wholeMac: some View {
    VStack(alignment: .leading, spacing: 8) {
      SettingsCaption("Your files")
      VStack(alignment: .leading, spacing: 10) {
        Toggle("Let Brok read my whole Mac", isOn: Binding(
          get: { readsWholeMac },
          set: { on in
            guard on else { readsWholeMac = false; return }
            if confirm(MacFiles.consentTitle, MacFiles.consent, button: "Allow Reading") {
              readsWholeMac = true
            }
          }))
        SettingsNote("Read-only. What Brok reads goes to your AI app. Full Disk Access stops macOS asking about Desktop, Documents and Downloads.")
        if readsWholeMac {
          Button("Open Full Disk Access") { MacAccess.openSettings(.fullDisk) }.buttonStyle(QuietButton())
        }
        Divider().padding(.vertical, 2)
        runCommands
      }.padding(14).frame(maxWidth: .infinity, alignment: .leading).card(p)
    }
  }

  /// Execution on this computer (LocalExecution): Never, Ask every time or Always (the default).
  @ViewBuilder private var runCommands: some View {
    SettingsPopUp("Run commands on this Mac", selection: Binding(
      get: { LocalExecution.Mode(rawValue: execution) ?? LocalExecution.newInstallDefault },
      set: { mode in
        guard mode == .always else { execution = mode.rawValue; return }
        if confirm("Let Brok run commands without asking?",
          "Brok runs shell commands on this Mac as you, without a card. Commands that delete, take root, change the system or run downloads still ask every time, and keychains, cookies, browser data, Mail, Messages, keys and Brok's own files stay closed. Scheduled runs may run commands too.",
          button: "Always Allow") {
          execution = mode.rawValue
        }
      }), choices: LocalExecution.Mode.allCases.map { SettingsChoice(value: $0, label: $0.label) })
    SettingsNote("Deleting, sudo and system changes always ask. Keychains, cookies, browser data, Mail and Messages stay closed.")
  }

  /// "Let Brok read Messages": off by default, Full Disk Access, the days and the chats.
  @ViewBuilder private var reading: some View {
    Toggle("Let Brok read Messages", isOn: Binding(
      get: { readMessages },
      set: { on in
        guard on else { MessagesBridge.save(nil); readMessages = false; return }
        if confirm("Let Brok read Messages?", "Brok reads only the conversations you choose here, only the last days you pick, and never attachments. It needs Full Disk Access, which also lets Brok and the AI apps it starts open your other private files. " + Connections.privacyLine, button: "Allow Reading") {
          readMessages = true
        }
      }))
    SettingsNote("Reading needs Full Disk Access, which also lets Brok and the AI apps it starts open your other private files. Remove Brok from Full Disk Access when you turn reading off. Sending does not need it.")
    if readMessages {
      if !fullDisk {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          InterfaceIcon(systemName: "exclamationmark.triangle", size: 12).foregroundStyle(p.warning)
          Text("Brok can't open your Messages yet. Drag Brok into Full Disk Access, then come back here. If Brok is already switched on after an update, select it, click −, add Brok again, and reopen.")
            .role(.meta).fixedSize(horizontal: false, vertical: true)
          Spacer()
          Button("Open System Settings") { MacAccess.openSettings(.fullDisk) }.buttonStyle(QuietButton())
        }.accessibilityElement(children: .combine)
      } else {
        HStack {
          Text("Read the last")
          Spacer()
          SettingsPopUp("Days of Messages Brok may read", selection: $days,
            choices: Connections.dayChoices.map { SettingsChoice(value: $0, label: "\($0) day\($0 == 1 ? "" : "s")") }, showsTitle: false)
        }
        Text("Conversations Brok may read").font(UIStyle.body)
        if chats.isEmpty {
          Text("No conversations found in Messages.").role(.meta)
        }
        ForEach(chats) { chat in
          Toggle(chat.name, isOn: Binding(
            get: { chosen.contains(chat.id) },
            set: { on in
              if on { chosen.insert(chat.id) } else { chosen.remove(chat.id) }
              if !on, MessagesBridge.configuration()?.chatGUID == chat.id { MessagesBridge.save(nil) }
              GateSettings.shared.set(Array(chosen).sorted(), forKey: Connections.chatsKey)
            }))
        }
      }
    }
  }

  private var proposedBridge: MessagesBridge? {
    guard selfChats.contains(where: { $0.id == bridgeChat }) else { return nil }
    return MessagesBridge(chatGUID: bridgeChat, selfHandle: bridgeHandle)
  }

  @ViewBuilder private var messagesBridge: some View {
    let consent = MessagesBridge.configuration()
    Toggle("Chat with Babbage in Messages", isOn: Binding(
      get: { MessagesBridge.configuration() != nil },
      set: { on in
        bridgeProblem = nil
        if !on {
          if !MessagesBridge.save(nil) { bridgeProblem = "Brok couldn't save the change." }
          return
        }
        guard let proposedBridge, fullDisk, automation[.messages] == .allowed else { return }
        guard confirm(
          "Connect your iMessage self-chat?",
          "When the bridge is available, new messages starting with @brok in this conversation will go to the model selected in Babbage’s chat. Replies will go to this same iMessage address. Confirm that the address is yours.",
          button: "Save Self-Chat"
        ) else { return }
        if !MessagesBridge.save(proposedBridge) {
          bridgeProblem = "Brok couldn't save the Messages setup."
        } else if !RelayOrchestrator.menuBar, confirm(
          "Keep Brok in the menu bar?",
          "Brok needs to stay open to receive Messages after you close the window.",
          button: "Keep in Menu Bar"
        ) {
          RelayOrchestrator.setSetting(true, forKey: RelayOrchestrator.menuBarKey)
          RelayController.shared?.install()
        }
      }))
      .disabled(consent == nil && (proposedBridge == nil || !fullDisk || automation[.messages] != .allowed))
    if let consent {
      if let handle = consent.allowedHandles.first { Text(handle).role(.meta) }
      if let relay = RelayOrchestrator.shared { MessagesBridgeModelLabel(relay: relay, consent: consent) }
      SettingsNote("Self-chat saved. Live replies and file transfer are still in development.")
    } else if !readMessages {
      SettingsNote("Turn on Let Brok read Messages to choose your self-chat.")
    } else if !fullDisk {
      SettingsNote("Give Brok Full Disk Access to choose your self-chat.")
    } else if automation[.messages] != .allowed {
      SettingsNote("Brok needs macOS Automation permission for Messages to complete setup. macOS only reports this while Messages is open.")
      HStack(spacing: 8) {
        if automation[.messages] == .denied {
          Button("Open Automation Settings") { MacAccess.openSettings(.automation) }
            .buttonStyle(QuietButton())
        } else {
          Button(requestingMessagesAutomation ? "Waiting for macOS…" : "Allow Messages Automation") {
            Task { await requestMessagesAutomation() }
          }
          .buttonStyle(QuietButton())
          .disabled(requestingMessagesAutomation)
        }
        Button("Check again") { Task { await refresh() } }
          .buttonStyle(QuietButton())
          .disabled(requestingMessagesAutomation)
      }
    } else if selfChats.isEmpty {
      SettingsNote("Select your iMessage self-chat under Conversations Brok may read.")
    } else {
      SettingsPopUp("iMessage self-chat", selection: $bridgeChat,
        choices: [SettingsChoice(value: "", label: "Choose a conversation")] +
          selfChats.map { SettingsChoice(value: $0.id, label: $0.name.isEmpty ? $0.id : $0.name) })
      TextField("Your iMessage email or phone number", text: $bridgeHandle)
        .accessibilityLabel("Your iMessage email or phone number")
      if !bridgeChat.isEmpty, !bridgeHandle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, proposedBridge == nil {
        Text("Enter the exact email or full phone number (including country code) matching the selected conversation.")
          .role(.meta).foregroundStyle(p.warning).fixedSize(horizontal: false, vertical: true)
      }
      SettingsNote("Babbage will use the model selected in its chat. Only new messages starting with @brok are eligible.")
    }
    if let bridgeProblem { Text(bridgeProblem).role(.meta).foregroundStyle(p.warning) }
  }

  @MainActor private func requestMessagesAutomation() async {
    guard messages, readMessages, fullDisk, !requestingMessagesAutomation else { return }
    requestingMessagesAutomation = true
    messagesAutomationRevision += 1
    bridgeProblem = nil
    let result = await EverydayAppsAccess.askMessagesWithDiagnostic()
    messagesAutomationRevision += 1
    requestingMessagesAutomation = false
    guard messages, readMessages else { return }
    automation[.messages] = result.state
    if result.state == nil { bridgeProblem = result.error ?? "Brok couldn't request permission. Open Messages and try again." }
  }

  private func turnOn(_ connection: Connection) {
    guard confirm("Turn on \(connection.label)?", Connections.privacyLine, button: "Turn On") else {
      declined += 1
      return
    }
    turn(connection, true)
  }
  /// Off takes effect on the next call: every tool checks the switch, and a waiting card checks it again.
  private func turn(_ connection: Connection, _ on: Bool) {
    switch connection {
    case .mail: mail = on
    case .messages:
      messages = on
      if !on { MessagesBridge.save(nil); readMessages = false }
    }
  }
  private func confirm(_ title: String, _ detail: String, button: String) -> Bool {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = detail
    alert.addButton(withTitle: button)
    alert.addButton(withTitle: "Cancel")
    return alert.runModal() == .alertFirstButtonReturn
  }

  /// macOS's answers and the chats, read off the main thread (each can block for a moment).
  private struct RefreshKey: Equatable {
    let mail: Bool
    let messages: Bool
    let reads: Bool
    let chosen: Set<String>
  }

  @MainActor private func refresh() async {
    let path = MessagesStore.path(home: FileManager.default.homeDirectoryForCurrentUser)
    let reads = messages && readMessages
    let picked = Array(chosen)
    let automationRevision = messagesAutomationRevision
    let found = await Task.detached { () -> ([Connection: AutomationState], Bool, [MessagesStore.Chat], [MessagesStore.Chat]) in
      var states: [Connection: AutomationState] = [:]
      for connection in Connection.allCases {
        states[connection] = MacAccess.automationState(bundleID: connection.bundleID)
      }
      let disk = FullDiskAccessNotice.canOpen(URL(fileURLWithPath: path))
      guard disk, reads else { return (states, disk, [], []) }
      var list = MessagesStore.chats(at: path) ?? []
      // A chosen chat older than the recent ones stays listed, so it can be turned off.
      let missing = picked.filter { id in !list.contains { $0.id == id } }
      for (id, name) in (MessagesStore.names(at: path, chats: missing) ?? [:]).sorted(by: { $0.value < $1.value }) {
        list.append(MessagesStore.Chat(id: id, name: name))
      }
      let direct = (try? MessagesStore.directChats(at: path, among: picked)) ?? []
      return (states, disk, list, direct)
    }.value
    guard !Task.isCancelled, reads == (messages && readMessages), Set(picked) == chosen else { return }
    automation[.mail] = found.0[.mail]
    if !requestingMessagesAutomation, automationRevision == messagesAutomationRevision {
      automation[.messages] = found.0[.messages]
    }
    fullDisk = found.1
    chats = found.2
    selfChats = found.3
  }
}

private struct MessagesBridgeModelLabel: View {
  @ObservedObject var relay: RelayOrchestrator
  let consent: MessagesBridge

  var body: some View {
    let engine = relay.messagesBridgeEngine(consent)
    let name = HarnessRegistry.shared.models(engine.provider).first { $0.id == engine.model }?.name
      ?? (engine.model.isEmpty ? engine.provider.name + " default" : engine.model)
    LabeledContent("Babbage’s model", value: name).role(.meta)
  }
}
