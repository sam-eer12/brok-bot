import BrokKit
import SwiftUI

/// The Create new Bot dialog (`TeamSheets.Kind.newBrok`), opened by every New bot: the sidebar's
/// + menu, File › New bot… (⌃⌘N) and a team's Add Assistant menu. A large live preview of the
/// face, the name field, the 13 shapes and the 12 colours, then Cancel and Create (off while the
/// name is empty or taken). The same form edits a bot's look later (`Kind.editLook`), from its row
/// menu and its settings. Return creates, Esc cancels; made, its chat opens with the message box
/// ready.
struct NewBrokSheet: View {
  /// The bot whose look changes; nil makes a new one.
  var editing: String? = nil
  var body: some View {
    if let relay = BrokSurface.controller?.relay {
      BotLookForm(relay: relay, editing: editing)
    } else {
      BrokUnavailable().frame(width: 440, height: 200)
    }
  }
}

private struct BotLookForm: View {
  @ObservedObject var relay: RelayOrchestrator
  let editing: String?
  @ObservedObject private var board = AssistantSidebarState.shared
  @State private var name = ""
  @State private var shape = BotLook.defaultShape
  @State private var colour = BotLook.defaultColour
  @State private var problem: String?
  @State private var making = false
  @FocusState private var focused: Bool
  @Environment(\.palette) var p
  private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var editedProfile: RelayProfile? { editing.flatMap { id in relay.team.profiles.first { $0.id == id } } }
  private var off: Bool { trimmed.isEmpty || problem != nil || making }
  private var ink: Color { Color(hex: BotLook.colour(colour)?.rgb ?? 0x7E7E7E) }

  var body: some View {
    VStack(spacing: 0) {
      header
      Divider().overlay(p.line)
      VStack(spacing: 22) {
        BotFaceView(shape: shape, colour: ink, size: 132, seed: "preview", closedEyes: trimmed.isEmpty && editing == nil)
          .animation(.spring(response: 0.3, dampingFraction: 0.7), value: shape)
          .padding(.top, 6)
        field
        if let problem {
          Text(verbatim: problem).font(UIStyle.meta).foregroundStyle(p.danger).fixedSize(horizontal: false, vertical: true)
            .padding(.top, -12)
        }
        shapes
        colours
      }
      .padding(.horizontal, 24).padding(.vertical, 22)
      Divider().overlay(p.line)
      footer
    }
    .frame(width: 440)
    .background(p.raised)
    .onAppear {
      if let profile = editedProfile {
        name = profile.name
        shape = BotLook.shape(stored: profile.shape, id: profile.id)
        colour = BotLook.colour(profile.colour)?.key ?? BotLook.defaultColour
      }
      focused = true
    }
    .onChange(of: name) { _, _ in
      let others = relay.team.profiles.filter { $0.id != editing }.map(\.name)
      problem = AssistantRowRules.nameProblem(trimmed, roster: others)
    }
  }

  private var header: some View {
    HStack {
      Text(editing == nil ? "Create new Bot" : "Change look").font(UIStyle.font(17, weight: .semibold)).foregroundStyle(p.ink)
        .accessibilityAddTraits(.isHeader)
      Spacer()
      Button { TeamSheets.shared.dismiss() } label: {
        InterfaceIcon(systemName: "xmark", size: 13).foregroundStyle(p.secondary).frame(width: 26, height: 26)
          .contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityLabel("Close").keyboardShortcut(.cancelAction)
    }
    .padding(.horizontal, 20).frame(height: 56)
  }

  private var field: some View {
    let ring = RoundedRectangle(cornerRadius: 12, style: .continuous)
    return TextField("Name your Bot", text: $name)
      .textFieldStyle(.plain).font(UIStyle.font(15)).foregroundStyle(p.ink).multilineTextAlignment(.center)
      .focused($focused)
      .disabled(making)
      .onSubmit(make)
      .accessibilityLabel("Bot's name")
      .padding(.horizontal, 14).frame(height: 44)
      .overlay(ring.strokeBorder(problem == nil ? p.wash(0.15) : p.danger, lineWidth: 1))
  }

  /// The shapes in rows of five, centred: 5, 5, then 3.
  private var shapes: some View {
    let rows: [[String]] = stride(from: 0, to: BotLook.shapes.count, by: 5).map {
      Array(BotLook.shapes[$0..<min($0 + 5, BotLook.shapes.count)])
    }
    return VStack(spacing: 10) {
      ForEach(rows, id: \.self) { row in
        HStack(spacing: 14) {
          ForEach(row, id: \.self) { each in
            let chosen = each == shape
            Button { shape = each } label: {
              BotFaceView(shape: each, colour: ink, size: 40, seed: each, animated: false)
                .padding(6)
                .background(Circle().fill(chosen ? p.selected : .clear))
                .overlay(Circle().strokeBorder(chosen ? p.borderStrong : .clear, lineWidth: 1.5))
                .contentShape(Circle())
            }
            .buttonStyle(.pressable)
            .help(BotLook.shapeNames[each] ?? each)
            .accessibilityLabel(BotLook.shapeNames[each] ?? each)
            .accessibilityAddTraits(chosen ? [.isButton, .isSelected] : .isButton)
          }
        }
      }
    }
    .accessibilityElement(children: .contain).accessibilityLabel("Shape")
  }

  private var colours: some View {
    let rows = [Array(BotLook.colours.prefix(6)), Array(BotLook.colours.dropFirst(6))]
    return VStack(spacing: 12) {
      ForEach(0..<rows.count, id: \.self) { index in
        HStack(spacing: 18) {
          ForEach(rows[index], id: \.key) { swatch in
            let chosen = swatch.key == colour
            Button { colour = swatch.key } label: {
              Circle().fill(Color(hex: swatch.rgb)).frame(width: 30, height: 30)
                .overlay(Circle().strokeBorder(p.line, lineWidth: p.isDark ? 0 : 1))
                .padding(4)
                .overlay(Circle().strokeBorder(chosen ? p.ink.opacity(0.7) : .clear, lineWidth: 2))
                .contentShape(Circle())
            }
            .buttonStyle(.pressable)
            .help(swatch.name)
            .accessibilityLabel(swatch.name)
            .accessibilityAddTraits(chosen ? [.isButton, .isSelected] : .isButton)
          }
        }
      }
    }
    .accessibilityElement(children: .contain).accessibilityLabel("Colour")
  }

  private var footer: some View {
    HStack(spacing: 10) {
      Spacer()
      Button("Cancel") { TeamSheets.shared.dismiss() }.buttonStyle(QuietButton())
      Button(action: make) {
        if making { ShimmerText(text: editing == nil ? "Creating…" : "Saving…", font: UIStyle.body, color: p.onSolid) }
        else { Text(editing == nil ? "Create" : "Save") }
      }
      .buttonStyle(PrimaryButton()).keyboardShortcut(.defaultAction)
      .disabled(off).opacity(off && !making ? 0.4 : 1)
      .accessibilityLabel(making ? "Creating the bot" : editing == nil ? "Create" : "Save")
    }
    .padding(.horizontal, 20).frame(height: 64)
  }

  /// The person's own words name it, so it is made at once (`makeAssistant(named:)`) and wears
  /// the shape and colour chosen here; its chat then opens. Editing saves the name and look.
  private func make() {
    guard !making, !trimmed.isEmpty else { return }
    let others = relay.team.profiles.filter { $0.id != editing }.map(\.name)
    if let refusal = AssistantRowRules.nameProblem(trimmed, roster: others) {
      problem = refusal
      return
    }
    making = true
    let clean: String = RelayProfile.cleanName(trimmed)
    Task { @MainActor in
      await Task.yield()
      if let editing { save(editing, clean) } else { create(clean) }
    }
  }
  private func save(_ id: String, _ clean: String) {
    if let profile = editedProfile, clean != profile.name, !relay.renameProfile(id, to: clean) {
      making = false
      problem = "Another bot is called \(clean)."
      return
    }
    relay.setLook(id, shape: shape, colour: colour)
    making = false
    TeamSheets.shared.dismiss()
  }
  private func create(_ clean: String) {
    let before: Set<String> = Set(relay.team.profiles.map(\.id))
    if let refusal = relay.makeAssistant(named: clean) {
      making = false
      problem = refusal
      return
    }
    making = false
    TeamSheets.shared.dismiss()
    guard let made = relay.team.profiles.first(where: { !before.contains($0.id) }) else { return }
    relay.setLook(made.id, shape: shape, colour: colour, quiet: true)
    board.lastClicked = (nil, made.id)
    if relay.openAssistant(made.id) { board.switched() }
    NotificationCenter.default.post(name: BrokSurface.focus, object: nil)
  }
}

extension RelayOrchestrator {
  /// A bot's shape and colour: one journaled change, with Undo on its toast unless `quiet` (the
  /// look a new bot was made with).
  func setLook(_ id: String, shape: String, colour: String, quiet: Bool = false) {
    let name = profileName(id)
    let summary = "Changed \(name)'s look"
    guard changeTeam(summary, { $0.settingLook(id, shape: shape, colour: colour) }) else { return }
    if !quiet { ToastCenter.shared.show(summary + ".") }
  }
}
