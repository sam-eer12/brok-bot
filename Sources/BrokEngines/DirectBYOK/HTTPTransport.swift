import Foundation

public struct HTTPStreamResponse: Sendable {
  public var statusCode: Int
  public var headers: [String: String]
  public var body: AsyncThrowingStream<Data, Error>

  public init(
    statusCode: Int,
    headers: [String: String] = [:],
    body: AsyncThrowingStream<Data, Error>
  ) {
    self.statusCode = statusCode
    self.headers = headers
    self.body = body
  }

  public var retryAfterSeconds: Double? {
    for (k, v) in headers where k.lowercased() == "retry-after" {
      if let parsed = Double(v.trimmingCharacters(in: .whitespaces)) {
        return max(0, parsed)
      }
    }
    return nil
  }
}

public protocol HTTPTransport: Sendable {
  func stream(_ request: URLRequest) async throws -> HTTPStreamResponse
}

public struct URLSessionHTTPTransport: HTTPTransport {
  private let session: URLSession

  public init(session: URLSession = .shared) {
    self.session = session
  }

  public func stream(_ request: URLRequest) async throws -> HTTPStreamResponse {
    let (bytes, response) = try await session.bytes(for: request)
    guard let httpResponse = response as? HTTPURLResponse else {
      throw URLError(.badServerResponse)
    }
    var headers: [String: String] = [:]
    for (key, value) in httpResponse.allHeaderFields {
      if let k = key as? String, let v = value as? String {
        headers[k] = v
      }
    }

    let bodyStream = AsyncThrowingStream<Data, Error> { continuation in
      let task = Task {
        var buffer = Data()
        buffer.reserveCapacity(4096)
        do {
          for try await byte in bytes {
            buffer.append(byte)
            if buffer.count >= 256 || byte == 0x0A {
              continuation.yield(buffer)
              buffer.removeAll(keepingCapacity: true)
            }
          }
          if !buffer.isEmpty {
            continuation.yield(buffer)
          }
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }

    return HTTPStreamResponse(
      statusCode: httpResponse.statusCode,
      headers: headers,
      body: bodyStream
    )
  }
}
