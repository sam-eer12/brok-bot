#if DEBUG
import AppKit
import BrokKit
import Combine
import SwiftUI

/// A keystroke publishes on the draft alone (`ComposerDraft`): views that follow the surface or
/// the model (the chat, the sidebar, the dock) are not redrawn for it, while the composer, and
/// what reacts to typing, still follow every change. Part of `--verify-transcript-performance`.
@MainActor func checkComposerDraftIsolation(agent: AgentModel) async throws {
  func check(_ condition: Bool, _ label: String) throws {
    guard condition else { throw BrokError.invalid("Composer draft: " + label) }
    print("PASS: " + label)
  }
  let surface = BrokSurface.main
  let surfaceBefore = surface.draft
  let agentBefore = agent.draft
  defer {
    surface.draft = surfaceBefore
    agent.draft = agentBefore
  }

  var surfacePublications = 0
  var surfaceDraftPublications = 0
  let surfaceWatch = surface.objectWillChange.sink { surfacePublications += 1 }
  let surfaceDraftWatch = surface.composerDraft.objectWillChange.sink { surfaceDraftPublications += 1 }
  let typed = "Book a table for two"
  surface.draft = ""
  surfaceDraftPublications = 0
  for character in typed { surface.draft.append(character) }
  try check(surfacePublications == 0, "typing in Brok's composer publishes nothing on the surface")
  try check(surfaceDraftPublications == typed.count && surface.draft == typed,
    "every keystroke in Brok's composer publishes on its draft")
  withExtendedLifetime((surfaceWatch, surfaceDraftWatch)) {}

  var agentPublications = 0
  var agentDraftPublications = 0
  let agentWatch = agent.objectWillChange.sink { agentPublications += 1 }
  let agentDraftWatch = agent.composerDraft.objectWillChange.sink { agentDraftPublications += 1 }
  // A slash command: the first keystroke of any other draft starts the router's helper.
  let command = "/compact"
  agent.draft = ""
  agentDraftPublications = 0
  for character in command { agent.draft.append(character) }
  try check(agentPublications == 0, "typing in the task composer publishes nothing on the model")
  try check(agentDraftPublications == command.count && agent.draft == command,
    "every keystroke in the task composer publishes on its draft")
  withExtendedLifetime((agentWatch, agentDraftWatch)) {}

  // The real pieces RelayPanelView uses: the view that follows the surface draws once, the
  // composer inside `Observing` follows each keystroke, and `OnDraftChange` still runs for each.
  final class Counts {
    var panel = 0
    var composer = 0
    var changes = 0
    var shown = ""
  }
  struct Composer: View {
    let text: String
    let counts: Counts
    var body: some View {
      counts.composer += 1
      counts.shown = text
      return Text(text)
    }
  }
  struct Panel: View {
    @ObservedObject var surface: BrokSurface
    let counts: Counts
    var body: some View {
      counts.panel += 1
      return VStack {
        Text("The chat")
        Observing(surface.composerDraft) { Composer(text: surface.draft, counts: counts) }
      }
      .modifier(OnDraftChange(draft: surface.composerDraft) { counts.changes += 1 })
    }
  }
  let counts = Counts()
  surface.draft = ""
  let host = NSHostingView(rootView: Panel(surface: surface, counts: counts).frame(width: 320, height: 80))
  let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 80), styleMask: [.borderless],
                        backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  window.contentView = host
  defer { window.contentView = nil; window.close() }
  func settle() async {
    try? await Task.sleep(nanoseconds: 30_000_000)
    host.layoutSubtreeIfNeeded()
    host.displayIfNeeded()
  }
  await settle()
  let panelBefore = counts.panel
  let composerBefore = counts.composer
  let keys = "Hello"
  for character in keys {
    surface.draft.append(character)
    await settle()
  }
  try check(counts.panel == panelBefore,
    "\(keys.count) keystrokes redraw the panel \(counts.panel - panelBefore) times (none)")
  try check(counts.composer >= composerBefore + keys.count && counts.shown == keys,
    "the composer redraws for each keystroke and shows the whole draft")
  try check(counts.changes == keys.count, "the panel's draft reactions run once per keystroke")
  surface.draft = ""
  await settle()
  try check(counts.shown.isEmpty && counts.panel == panelBefore, "clearing the draft (a send) reaches the composer alone")
}
#endif
