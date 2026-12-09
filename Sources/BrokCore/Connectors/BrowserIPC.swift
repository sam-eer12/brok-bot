import Darwin
import Foundation

public struct BrowserIPCRequest: Codable, Equatable, Sendable {
  public var sessionID: String
  public var action: BrowserToolAction

  public init(sessionID: String = "brok-mcp-default", action: BrowserToolAction) {
    self.sessionID = sessionID
    self.action = action
  }
}

public struct BrowserIPCResponse: Codable, Equatable, Sendable {
  public var ok: Bool
  public var output: UntrustedToolOutput?
  public var error: String?

  public init(ok: Bool, output: UntrustedToolOutput? = nil, error: String? = nil) {
    self.ok = ok
    self.output = output
    self.error = error
  }
}

public enum BrowserIPCError: Error, LocalizedError, Sendable {
  case pathTooLong(String)
  case socketFailed(Int32)
  case invalidResponse

  public var errorDescription: String? {
    switch self {
    case .pathTooLong(let path): return "Unix socket path exceeds 104 bytes: \(path)"
    case .socketFailed(let err): return "Browser IPC socket error (\(err))."
    case .invalidResponse: return "Invalid Browser IPC response."
    }
  }
}

/// POSIX Unix domain socket server connecting `brok-browser-mcp` child processes
/// to `BrokMac`'s live `BrowserProviderPort` (`LocalWebKitBrowserProvider`).
public actor BrowserIPCSocketServer {
  public typealias Handler = @Sendable (BrowserIPCRequest) async -> BrowserIPCResponse

  private let socketURL: URL
  private let handler: Handler
  private var listenFD: Int32 = -1
  private var acceptTask: Task<Void, Never>?

  public init(socketURL: URL, handler: @escaping Handler) {
    self.socketURL = socketURL
    self.handler = handler
  }

  public func start() throws {
    guard listenFD < 0 else { return }
    let parent = socketURL.deletingLastPathComponent()
    try FileManager.default.createDirectory(
      at: parent,
      withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700]
    )
    unlink(socketURL.path)

    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw BrowserIPCError.socketFailed(errno) }

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = Array(socketURL.path.utf8)
    let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
    guard pathBytes.count < maxLen else {
      Darwin.close(fd)
      throw BrowserIPCError.pathTooLong(socketURL.path)
    }

    withUnsafeMutableBytes(of: &addr.sun_path) { rawPtr in
      rawPtr.initializeMemory(as: UInt8.self, repeating: 0)
      for (i, byte) in pathBytes.enumerated() {
        rawPtr[i] = byte
      }
    }

    let bindResult = withUnsafePointer(to: &addr) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
        Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard bindResult == 0 else {
      let err = errno
      Darwin.close(fd)
      throw BrowserIPCError.socketFailed(err)
    }

    chmod(socketURL.path, 0o600)
    guard listen(fd, 16) == 0 else {
      let err = errno
      Darwin.close(fd)
      throw BrowserIPCError.socketFailed(err)
    }

    listenFD = fd
    let handlerCopy = handler
    acceptTask = Task.detached {
      while !Task.isCancelled {
        let clientFD = Darwin.accept(fd, nil, nil)
        if clientFD < 0 {
          if errno == EINTR { continue }
          break
        }
        Task.detached {
          await Self.handleClient(clientFD: clientFD, handler: handlerCopy)
        }
      }
    }
  }

  public func stop() {
    acceptTask?.cancel()
    acceptTask = nil
    if listenFD >= 0 {
      Darwin.close(listenFD)
      listenFD = -1
    }
    unlink(socketURL.path)
  }

  private static func handleClient(clientFD: Int32, handler: Handler) async {
    defer { Darwin.close(clientFD) }
    guard let lineData = readLine(from: clientFD),
          let request = try? JSONDecoder().decode(BrowserIPCRequest.self, from: lineData)
    else {
      if let errData = try? JSONEncoder().encode(BrowserIPCResponse(ok: false, error: "Invalid request")) {
        writeLine(errData, to: clientFD)
      }
      return
    }
    let response = await handler(request)
    if let respData = try? JSONEncoder().encode(response) {
      writeLine(respData, to: clientFD)
    }
  }

  fileprivate static func readLine(from fd: Int32) -> Data? {
    var data = Data()
    var byte: UInt8 = 0
    while true {
      let n = Darwin.read(fd, &byte, 1)
      if n <= 0 { break }
      if byte == 0x0A { break }
      data.append(byte)
      if data.count > 1_048_576 { break }
    }
    return data.isEmpty ? nil : data
  }

  fileprivate static func writeLine(_ data: Data, to fd: Int32) {
    var payload = data
    payload.append(0x0A)
    payload.withUnsafeBytes { raw in
      guard let base = raw.baseAddress else { return }
      var sent = 0
      while sent < payload.count {
        let n = Darwin.write(fd, base.advanced(by: sent), payload.count - sent)
        if n <= 0 { break }
        sent += n
      }
    }
  }
}

/// Synchronous Unix-socket client used by `brok-browser-mcp` to forward browser tool calls
/// to the live `BrokMac` host.
public struct BrowserIPCSocketClient: Sendable {
  public let socketURL: URL

  public init(socketURL: URL) {
    self.socketURL = socketURL
  }

  public func send(_ request: BrowserIPCRequest) throws -> BrowserIPCResponse {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw BrowserIPCError.socketFailed(errno) }
    defer { Darwin.close(fd) }

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = Array(socketURL.path.utf8)
    let maxLen = MemoryLayout.size(ofValue: addr.sun_path)
    guard pathBytes.count < maxLen else {
      throw BrowserIPCError.pathTooLong(socketURL.path)
    }

    withUnsafeMutableBytes(of: &addr.sun_path) { rawPtr in
      rawPtr.initializeMemory(as: UInt8.self, repeating: 0)
      for (i, byte) in pathBytes.enumerated() {
        rawPtr[i] = byte
      }
    }

    let connectRes = withUnsafePointer(to: &addr) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
        Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard connectRes == 0 else {
      throw BrowserIPCError.socketFailed(errno)
    }

    let reqData = try JSONEncoder().encode(request)
    BrowserIPCSocketServer.writeLine(reqData, to: fd)

    guard let respData = BrowserIPCSocketServer.readLine(from: fd) else {
      throw BrowserIPCError.invalidResponse
    }
    return try JSONDecoder().decode(BrowserIPCResponse.self, from: respData)
  }
}
