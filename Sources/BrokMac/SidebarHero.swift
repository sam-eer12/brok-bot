import BrokKit
import SwiftUI

// The sidebar's look: the main bot (Babbage) as a large face centred at the top, the bots the
// person made under it as two-line rows (face, name, last words), and round chrome buttons.

/// A round chrome button (the sidebar's search, + and Marketplace): a filled circle that lifts
/// on hover and darkens while pressed.
struct SidebarCircleButtonStyle: ButtonStyle {
  var diameter: CGFloat = 30
  func makeBody(configuration: Configuration) -> some View {
    CircleBody(configuration: configuration, diameter: diameter)
  }
  private struct CircleBody: View {
    let configuration: ButtonStyleConfiguration
    let diameter: CGFloat
    @State private var hovered = false
    @Environment(\.palette) private var p
    var body: some View {
      configuration.label
        .foregroundStyle(p.ink.opacity(0.9))
        .frame(width: diameter, height: diameter)
        .background(Circle().fill(configuration.isPressed ? p.selected : hovered ? p.hover : p.track))
        .overlay(Circle().strokeBorder(p.line, lineWidth: UIStyle.hairline))
        .contentShape(Circle())
        .onHover { hovered = $0 }
    }
  }
}

/// The person's initials for the footer: the first letters of their first two names.
enum SidebarInitials {
  static func of(_ name: String) -> String {
    let words = name.split(whereSeparator: \.isWhitespace).prefix(2)
    let letters = words.compactMap(\.first).map { String($0).uppercased() }.joined()
    return letters.isEmpty ? "?" : letters
  }
}

extension RelayOrchestrator {
  /// The last words in `profileID`'s own chat, on one line: what its sidebar row shows under its
  /// name. A live run's newest message wins over the saved chat. Nil before it has said anything.
  func lastWords(of profileID: String) -> String? {
    guard let thread = knownMainThread(of: profileID) else { return nil }
    let messages = agent.hub.latest(for: thread)?.transcript
      ?? agent.conversations.first { $0.id == thread }?.messages ?? []
    guard let text = messages.last(where: { !$0.text.isEmpty })?.text else { return nil }
    let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
    let plain = line.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
      .trimmingCharacters(in: .whitespaces)
    return plain.isEmpty ? nil : String(plain.prefix(160))
  }
}
