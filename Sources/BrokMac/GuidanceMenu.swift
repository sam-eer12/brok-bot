import AppKit
import BrokKit

/// Standard macOS Help actions, available independently of a tab or a running task.
@MainActor final class GuidanceMenu: NSObject {
  static let shared = GuidanceMenu()
  func install(in main: NSMenu) {
    let help = NSMenu(title: "Help")
    func add(_ title: String, _ action: Selector) {
      let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
      item.target = self
      help.addItem(item)
    }
    add("Talk to Brok", #selector(talkToBrok))
    add("Keyboard Shortcuts", #selector(shortcuts))
    help.addItem(.separator())
    add("Brok Website", #selector(website))
    add("Privacy Policy", #selector(privacy))
    let item = NSMenuItem(title: "Help", action: nil, keyEquivalent: "")
    item.submenu = help
    main.addItem(item)
    NSApp.helpMenu = help
  }
  @objc private func talkToBrok() {
    // Leave a nested confirmation or sign-in sheet in place; ordinary Settings can give the
    // conversation back without changing its draft or any setup choices.
    let window = (NSApp.delegate as? AppDelegate)?.window
    if window?.attachedSheet?.attachedSheet == nil, NSApp.modalWindow == nil,
      !BrokConnect.shared.presented {
      BrokRouter.browser?.showSettings = false
    }
    BrokRouter.bringWindowForward?()
    BrokRouter.show()
  }
  @objc private func shortcuts() { RelayController.shared?.openSettings("Keyboard") }
  @objc private func website() { open("https://github.com/sam-eer12/brok-bot") }
  @objc private func privacy() { open("https://github.com/sam-eer12/brok-bot/blob/main/docs/PRD.md") }
  private func open(_ address: String) {
    guard let browser = BrowserContext.browser else { return }
    browser.openInDefaultBrowser(address)
    BrokRouter.bringWindowForward?()
  }
}
