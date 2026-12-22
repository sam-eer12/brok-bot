import Darwin
import Dispatch
import Foundation

/// Coalesces Messages database and WAL changes. Stop this alongside the receiver on sleep,
/// revocation or disable. Re-enable with a new cursor snapshot before starting it again.
@MainActor public final class MessagesBridgeWakeups {
  private var files: [String: DispatchSourceFileSystemObject] = [:]
  private var fallback: DispatchSourceTimer?
  private var debounce: Task<Void, Never>?
  private var onWake: (() -> Void)?
  private var generation = UUID()

  public init() {}

  public func start(database path: String, onWake: @escaping () -> Void) {
    stop()
    self.onWake = onWake
    let generation = generation
    let paths = [path, path + "-wal", (path as NSString).deletingLastPathComponent]
    arm(paths, generation: generation)
    let timer = DispatchSource.makeTimerSource(queue: .main)
    timer.schedule(deadline: .now() + .seconds(15), repeating: .seconds(15), leeway: .seconds(2))
    timer.setEventHandler { [weak self] in
      MainActor.assumeIsolated {
        self?.changed(paths, generation: generation)
      }
    }
    fallback = timer
    timer.activate()
  }

  public func stop() {
    generation = UUID()
    debounce?.cancel()
    debounce = nil
    onWake = nil
    fallback?.cancel()
    fallback = nil
    for source in files.values { source.cancel() }
    files.removeAll()
  }

  isolated deinit { stop() }

  private func arm(_ paths: [String], generation: UUID) {
    for path in paths where files[path] == nil {
      let fd = open(path, O_EVTONLY | O_NOFOLLOW | O_CLOEXEC)
      guard fd >= 0 else { continue }
      let replaced: DispatchSource.FileSystemEvent = [.rename, .delete, .revoke]
      let source = DispatchSource.makeFileSystemObjectSource(
        fileDescriptor: fd, eventMask: [.write, .extend, .attrib, replaced], queue: .main)
      source.setCancelHandler { close(fd) }
      source.setEventHandler { [weak self, weak source] in
        MainActor.assumeIsolated {
          guard let self, let source, self.generation == generation else { return }
          if !source.data.intersection(replaced).isEmpty {
            source.cancel()
            self.files[path] = nil
          }
          self.changed(paths, generation: generation)
        }
      }
      files[path] = source
      source.activate()
    }
  }

  private func changed(_ paths: [String], generation: UUID) {
    guard self.generation == generation, debounce == nil else { return }
    debounce = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(250))
      guard !Task.isCancelled, let self, self.generation == generation else { return }
      self.debounce = nil
      self.arm(paths, generation: generation)
      self.onWake?()
    }
  }
}
