import BrokCore
import Darwin
import Foundation

public enum JSONRPCError: Error, LocalizedError, Sendable {
  case closed
  case malformedLine(String)
  case invalidResult(String)
  case remoteError(code: Int, message: String)

  public var errorDescription: String? {
    switch self {
    case .closed:
      return "JSON-RPC transport closed."
    case .malformedLine(let line):
      return "Malformed JSON-RPC message: \(line)"
    case .invalidResult(let message):
      return message
    case .remoteError(let code, let message):
      return "ACP error \(code): \(message)"
    }
  }
}

public protocol ACPByteTransport: Sendable {
  var incomingLines: AsyncThrowingStream<String, Error> { get }
  func sendLine(_ line: String) async throws
  func close() async
}

/// Subprocess stdio transport backed by Foundation `Process` + `Pipe`.
public actor SubprocessACPTransport: ACPByteTransport, HostedProcessPort {
  public nonisolated let incomingLines: AsyncThrowingStream<String, Error>
  private let process: Process
  private let stdinPipe: Pipe
  private let stdoutPipe: Pipe
  private let pidValue: pid_t

  public nonisolated var groupAlive: Bool {
    guard pidValue > 0 else { return false }
    return kill(-pidValue, 0) == 0
  }

  public init(
    executableURL: URL,
    arguments: [String],
    environment: [String: String],
    workingDirectory: URL? = nil
  ) throws {
    let proc = Process()
    proc.executableURL = executableURL
    proc.arguments = arguments
    proc.environment = environment
    if let workingDirectory {
      proc.currentDirectoryURL = workingDirectory
    }

    let inPipe = Pipe()
    let outPipe = Pipe()
    proc.standardInput = inPipe
    proc.standardOutput = outPipe

    var continuationRef: AsyncThrowingStream<String, Error>.Continuation?
    self.incomingLines = AsyncThrowingStream<String, Error> { cont in
      continuationRef = cont
    }
    let continuation = continuationRef!

    try proc.run()
    self.process = proc
    self.stdinPipe = inPipe
    self.stdoutPipe = outPipe
    self.pidValue = proc.processIdentifier

    let outHandle = outPipe.fileHandleForReading
    Task.detached {
      var buffer = Data()
      while true {
        let chunk = outHandle.availableData
        if chunk.isEmpty { break }
        buffer.append(chunk)
        while let newlineIdx = buffer.firstIndex(of: 0x0A) {
          let lineData = buffer[..<newlineIdx]
          buffer.removeSubrange(...newlineIdx)
          let line = String(decoding: lineData, as: UTF8.self).trimmingCharacters(in: .newlines)
          if !line.isEmpty {
            continuation.yield(line)
          }
        }
      }
      if !buffer.isEmpty {
        let trailing = String(decoding: buffer, as: UTF8.self).trimmingCharacters(in: .newlines)
        if !trailing.isEmpty {
          continuation.yield(trailing)
        }
      }
      continuation.finish()
    }
  }

  public func sendLine(_ line: String) async throws {
    guard let data = (line + "\n").data(using: .utf8) else { return }
    try stdinPipe.fileHandleForWriting.write(contentsOf: data)
  }

  public nonisolated func closeInput() {
    try? stdinPipe.fileHandleForWriting.close()
  }

  public nonisolated func signalGroup(_ signal: Int32) {
    guard pidValue > 0 else { return }
    _ = kill(-pidValue, signal)
    _ = kill(pidValue, signal)
  }

  public func close() async {
    await StopLadder.run(on: self)
  }
}

public struct JSONRPCIncomingRequest: Sendable {
  public var id: JSONValue
  public var method: String
  public var params: [String: JSONValue]
}

public struct JSONRPCNotification: Sendable {
  public var method: String
  public var params: [String: JSONValue]
}

/// Correlates newline-delimited JSON-RPC 2.0 requests, responses, and server notifications.
public actor JSONRPCClient {
  private let transport: any ACPByteTransport
  private var nextID: Int64 = 1
  private var pending: [String: CheckedContinuation<JSONValue, Error>] = [:]
  private var readTask: Task<Void, Never>?
  private var notificationHandler: (@Sendable (JSONRPCNotification) async -> Void)?
  private var requestHandler: (@Sendable (JSONRPCIncomingRequest) async -> JSONValue)?

  public init(transport: any ACPByteTransport) {
    self.transport = transport
  }

  public func start(
    onNotification: @escaping @Sendable (JSONRPCNotification) async -> Void,
    onRequest: @escaping @Sendable (JSONRPCIncomingRequest) async -> JSONValue
  ) {
    self.notificationHandler = onNotification
    self.requestHandler = onRequest
    guard readTask == nil else { return }

    let lines = transport.incomingLines
    readTask = Task { [weak self] in
      do {
        for try await line in lines {
          await self?.handleIncomingLine(line)
        }
        await self?.failAllPending(with: JSONRPCError.closed)
      } catch {
        await self?.failAllPending(with: error)
      }
    }
  }

  public func call(method: String, params: [String: JSONValue] = [:]) async throws -> JSONValue {
    let requestID = String(nextID)
    nextID += 1

    let payload: [String: Any] = [
      "jsonrpc": "2.0",
      "id": requestID,
      "method": method,
      "params": JSONValue.object(params).toFoundation(),
    ]
    let data = try JSONSerialization.data(withJSONObject: payload)
    let line = String(decoding: data, as: UTF8.self)

    return try await withCheckedThrowingContinuation { continuation in
      pending[requestID] = continuation
      Task {
        do {
          try await transport.sendLine(line)
        } catch {
          self.failPending(id: requestID, error: error)
        }
      }
    }
  }

  public func notify(method: String, params: [String: JSONValue] = [:]) async throws {
    let payload: [String: Any] = [
      "jsonrpc": "2.0",
      "method": method,
      "params": JSONValue.object(params).toFoundation(),
    ]
    let data = try JSONSerialization.data(withJSONObject: payload)
    try await transport.sendLine(String(decoding: data, as: UTF8.self))
  }

  public func close() async {
    readTask?.cancel()
    readTask = nil
    await transport.close()
    failAllPending(with: JSONRPCError.closed)
  }

  private func handleIncomingLine(_ line: String) async {
    guard let data = line.data(using: .utf8),
          let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let mapped = JSONValue.fromFoundation(raw)?.objectValue
    else {
      return
    }

    let idValue = mapped["id"]
    let idKey: String? = switch idValue {
    case .string(let s): s
    case .int(let i): String(i)
    default: nil
    }

    if let method = mapped["method"]?.stringValue {
      let params = mapped["params"]?.objectValue ?? [:]
      if let idValue {
        // Server-initiated request (e.g., session/request_permission) runs in a Task so awaiting
        // owner approval never blocks the incoming JSON-RPC reader loop.
        let req = JSONRPCIncomingRequest(id: idValue, method: method, params: params)
        let handler = requestHandler
        let transport = self.transport
        Task {
          let result = await handler?(req) ?? .object([:])
          let response: [String: Any] = [
            "jsonrpc": "2.0",
            "id": idValue.toFoundation(),
            "result": result.toFoundation(),
          ]
          if let encoded = try? JSONSerialization.data(withJSONObject: response) {
            try? await transport.sendLine(String(decoding: encoded, as: UTF8.self))
          }
        }
      } else {
        await notificationHandler?(JSONRPCNotification(method: method, params: params))
      }
      return
    }

    if let idKey, let continuation = pending.removeValue(forKey: idKey) {
      if let errObj = mapped["error"]?.objectValue {
        let code = Int(errObj["code"]?.intValue ?? -1)
        let message = errObj["message"]?.stringValue ?? "Unknown JSON-RPC error"
        continuation.resume(throwing: JSONRPCError.remoteError(code: code, message: message))
      } else {
        continuation.resume(returning: mapped["result"] ?? .null)
      }
    }
  }

  private func failPending(id: String, error: Error) {
    if let continuation = pending.removeValue(forKey: id) {
      continuation.resume(throwing: error)
    }
  }

  private func failAllPending(with error: Error) {
    let entries = pending
    pending.removeAll()
    for continuation in entries.values {
      continuation.resume(throwing: error)
    }
  }
}
