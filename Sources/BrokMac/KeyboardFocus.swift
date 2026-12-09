import AppKit
import SwiftUI

/// The keyboard's ring on a control that draws its own chrome (`ButtonSurface`, `PillButton`, the
/// settings switch), which a custom button style otherwise goes without: `UIStyle.focusRing`
/// points of `focus`, as far again outside the control's shape, shown only while the control
/// holds the keyboard. `focus` clears 3:1 on every plane (`ThemeTokens.iconPairs`). It appears
/// and goes at once: nothing about it moves.
private struct FocusRing<S: InsettableShape>: ViewModifier {
  var shape: S
  @Environment(\.isFocused) private var focused
  @Environment(\.palette) private var p
  @ObservedObject private var modality = KeyboardModality.shared
  func body(content: Content) -> some View {
    content
      .overlay {
        shape.inset(by: -UIStyle.focusRing * 2).strokeBorder(p.focus, lineWidth: UIStyle.focusRing)
          .opacity(focused && modality.keyboard ? 1 : 0).allowsHitTesting(false).accessibilityHidden(true)
      }
  }
}

/// How the person last moved around: with the keyboard (Tab, the arrows, Space) or the pointer.
/// Brok's own focus rings show only after keyboard navigation, as macOS draws its own: a click
/// that gives a row or a switch the keyboard never lights it in blue.
@MainActor final class KeyboardModality: ObservableObject {
  static let shared = KeyboardModality()
  @Published private(set) var keyboard = false
  private var monitor: Any?
  private init() {
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { event in
      MainActor.assumeIsolated {
        let navigates: Bool = event.type == .keyDown && Self.navigationKeys.contains(event.keyCode)
          && !event.modifierFlags.contains(.command)
        let next: Bool = event.type == .keyDown ? (navigates || KeyboardModality.shared.keyboard) : false
        if next != KeyboardModality.shared.keyboard { KeyboardModality.shared.keyboard = next }
      }
      return event
    }
  }
  /// Tab, Space, Return, the four arrows.
  private static let navigationKeys: Set<UInt16> = [48, 49, 36, 123, 124, 125, 126]
  /// Starts watching; called once at launch.
  static func start() { _ = shared }
}
extension View {
  func keyboardFocusRing<S: InsettableShape>(_ shape: S) -> some View { modifier(FocusRing(shape: shape)) }
}

extension NSAlert {
  /// A destructive confirm, after its buttons are added: the first button (Delete, Clear) is drawn
  /// as destructive and loses Return, and the keyboard rests on the last (Cancel), which takes
  /// Return. A stray Return or Space never deletes.
  func cancelByDefault() {
    guard let destructive = buttons.first, let cancel = buttons.last, destructive !== cancel else { return }
    destructive.hasDestructiveAction = true
    destructive.keyEquivalent = ""
    cancel.keyEquivalent = "\r"
    window.initialFirstResponder = cancel
  }
}
