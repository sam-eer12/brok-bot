import Foundation

/// Reads small regular files without following links or blocking on pipes and devices.
public enum SafeFileRead {
  public static func regularFile(_ path: String, limit: Int) -> Data? {
    let fd = open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    return regularFile(fd, limit: limit)
  }

  /// Reads beneath a known directory without following links at any level below it.
  public static func regularFile(_ relativePath: String, beneath root: URL, limit: Int) -> Data? {
    let components = relativePath.split(separator: "/", omittingEmptySubsequences: false)
    guard !components.isEmpty, components.allSatisfy({
      !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0")
    }) else { return nil }

    var directory = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard directory >= 0 else { return nil }
    defer { close(directory) }
    for name in components.dropLast() {
      let next = openat(directory, String(name), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      guard next >= 0 else { return nil }
      close(directory)
      directory = next
    }
    let fd = openat(directory, String(components[components.count - 1]), O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    return regularFile(fd, limit: limit)
  }

  private static func regularFile(_ fd: Int32, limit: Int) -> Data? {
    var info = stat()
    guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 65536)
    while data.count < limit {
      let n = read(fd, &buffer, min(buffer.count, limit - data.count))
      if n < 0 {
        if errno == EINTR { continue }
        return nil
      }
      if n == 0 { break }
      data.append(buffer, count: n)
    }
    return data
  }
}
