import AppKit
import Carbon
import SwiftUI

private final class HotKeyStorage: @unchecked Sendable {
  var hotKeyRef: EventHotKeyRef?
  var eventHandlerRef: EventHandlerRef?

  func clear() {
    if let hotKeyRef {
      UnregisterEventHotKey(hotKeyRef)
      self.hotKeyRef = nil
    }
    if let eventHandlerRef {
      RemoveEventHandler(eventHandlerRef)
      self.eventHandlerRef = nil
    }
  }

  deinit {
    clear()
  }
}

/// System-wide Carbon hotkey manager (`⌘E`) that works over every macOS application and Space.
@MainActor
public final class GlobalHotkeyManager {
  private let storage = HotKeyStorage()
  private var onTrigger: (() -> Void)?

  private static weak var activeInstance: GlobalHotkeyManager?

  public init() {}

  public func registerCommandE(onTrigger: @escaping @MainActor () -> Void) {
    unregister()
    self.onTrigger = onTrigger
    Self.activeInstance = self

    var eventSpec = EventTypeSpec(
      eventClass: OSType(kEventClassKeyboard),
      eventKind: UInt32(kEventHotKeyPressed)
    )
    let callback: EventHandlerUPP = { _, event, _ in
      var hotKeyID = EventHotKeyID()
      GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
      )
      if hotKeyID.signature == 0x42524F4B { // 'BROK'
        Task { @MainActor in
          GlobalHotkeyManager.activeInstance?.onTrigger?()
        }
      }
      return noErr
    }

    var handlerRef: EventHandlerRef?
    InstallEventHandler(
      GetApplicationEventTarget(),
      callback,
      1,
      &eventSpec,
      nil,
      &handlerRef
    )
    storage.eventHandlerRef = handlerRef

    let hotKeyID = EventHotKeyID(signature: 0x42524F4B, id: 1)
    var ref: EventHotKeyRef?
    RegisterEventHotKey(
      UInt32(kVK_ANSI_E),
      UInt32(cmdKey),
      hotKeyID,
      GetApplicationEventTarget(),
      0,
      &ref
    )
    storage.hotKeyRef = ref
  }

  public func unregister() {
    storage.clear()
    onTrigger = nil
  }
}

/// Floating non-activating Quick Bar `NSPanel` toggled system-wide by `⌘E`.
@MainActor
public final class FloatingQuickBarController {
  private var panel: NSPanel?
  private weak var state: BrokAppState?

  public init(state: BrokAppState) {
    self.state = state
  }

  public func toggle() {
    if let panel, panel.isVisible {
      panel.orderOut(nil)
      return
    }
    present()
  }

  public func present() {
    guard let state else { return }
    let panel = self.panel ?? makePanel(state: state)
    self.panel = panel

    let mouse = NSEvent.mouseLocation
    let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main
    if let screen {
      let frame = screen.visibleFrame
      let size = NSSize(width: 580, height: 74)
      panel.setFrame(
        NSRect(
          x: (frame.midX - size.width / 2).rounded(),
          y: (frame.midY + frame.height * 0.14).rounded(),
          width: size.width,
          height: size.height
        ),
        display: true
      )
    }
    panel.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  public func hide() {
    panel?.orderOut(nil)
  }

  private func makePanel(state: BrokAppState) -> NSPanel {
    let panel = NSPanel(
      contentRect: NSRect(x: 0, y: 0, width: 580, height: 74),
      styleMask: [.titled, .fullSizeContentView],
      backing: .buffered,
      defer: false
    )
    panel.titleVisibility = .hidden
    panel.titlebarAppearsTransparent = true
    panel.isFloatingPanel = true
    panel.level = .floating
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    panel.isMovableByWindowBackground = true
    panel.backgroundColor = .clear
    panel.contentView = NSHostingView(rootView: QuickBarView(state: state) { [weak self] in
      self?.hide()
    })
    return panel
  }
}

/// Serein-style floating Voice Pill resting at the bottom-center of the active screen above the Dock.
@MainActor
public final class VoicePillPanelController {
  public static let panelSize = NSSize(width: 160, height: 64)
  private var panel: NSPanel?
  private weak var state: BrokAppState?
  public private(set) var isShown = false

  public init(state: BrokAppState) {
    self.state = state
  }

  public func toggle() {
    if isShown {
      hide()
    } else {
      show()
    }
  }

  public func show() {
    guard let state else { return }
    let panel = self.panel ?? makePanel(state: state)
    self.panel = panel
    isShown = true

    let mouse = NSEvent.mouseLocation
    if let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main {
      let frame = screen.visibleFrame
      panel.setFrameOrigin(NSPoint(
        x: (frame.midX - Self.panelSize.width / 2).rounded(),
        y: frame.minY + 4
      ))
    }
    panel.orderFrontRegardless()
  }

  public func hide() {
    isShown = false
    panel?.orderOut(nil)
  }

  private func makePanel(state: BrokAppState) -> NSPanel {
    let panel = NSPanel(
      contentRect: NSRect(origin: .zero, size: Self.panelSize),
      styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered,
      defer: false
    )
    panel.isFloatingPanel = true
    panel.level = .statusBar
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.hidesOnDeactivate = false
    panel.contentView = NSHostingView(rootView: VoicePillCapsuleView(state: state))
    return panel
  }
}

public struct VoicePillCapsuleView: View {
  @Bindable public var state: BrokAppState

  public init(state: BrokAppState) {
    self.state = state
  }

  public var body: some View {
    let listening = state.voiceController.isListening
    Button {
      Task { await state.voiceController.toggleListening() }
    } label: {
      HStack(spacing: 8) {
        if listening {
          BrokStageView(state: state.visualState, tint: .sky, size: 22)
          Text("Listening…")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.white)
        } else {
          Capsule()
            .fill(Color.white.opacity(0.65))
            .frame(width: 24, height: 3)
        }
      }
      .frame(width: listening ? 128 : 42, height: listening ? 36 : 10)
      .background(Color(hex: 0x121212).opacity(0.92), in: Capsule())
      .overlay(Capsule().stroke(Color.white.opacity(0.16), lineWidth: 0.75))
      .shadow(color: .black.opacity(0.32), radius: 8, y: 3)
    }
    .buttonStyle(.plain)
    .animation(.spring(response: 0.28, dampingFraction: 0.8), value: listening)
    .help("Toggle Brok voice dictation")
  }
}
