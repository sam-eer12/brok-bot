import AppKit
import QuartzCore

/// One callback per interested view per display refresh. Stop the link when idle.
@MainActor final class StreamRenderScheduler: NSObject {
  static let shared = StreamRenderScheduler()
  private var link: CADisplayLink?
  private var callbacks: [ObjectIdentifier: () -> Void] = [:]

  func schedule(_ owner: AnyObject, _ action: @escaping () -> Void) {
    callbacks[ObjectIdentifier(owner)] = action
    guard link == nil else { return }
    guard let screen = NSScreen.main else {
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) { self.render() }
      return
    }
    link = screen.displayLink(target: self, selector: #selector(render))
    link?.add(to: .main, forMode: .common)
  }

  func cancel(_ owner: AnyObject) { callbacks[ObjectIdentifier(owner)] = nil }

  @objc private func render() {
    let current = callbacks
    callbacks.removeAll(keepingCapacity: true)
    for action in current.values { action() }
    if callbacks.isEmpty {
      link?.invalidate()
      link = nil
    }
  }
}
