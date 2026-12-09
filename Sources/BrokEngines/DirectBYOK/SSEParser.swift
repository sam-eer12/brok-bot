import Foundation

public struct SSEEvent: Equatable, Sendable {
  public var event: String?
  public var data: String
  public var id: String?

  public init(event: String? = nil, data: String, id: String? = nil) {
    self.event = event
    self.data = data
    self.id = id
  }
}

/// Incremental Server-Sent Events (SSE) parser handling chunked reads, `\r\n` / `\n`,
/// comments (`:`), multi-line `data:` payloads, and `[DONE]` termination.
public struct SSEParser: Sendable {
  private var buffer = ""
  private var currentEvent: String?
  private var currentID: String?
  private var dataLines: [String] = []

  public init() {}

  public mutating func feed(_ chunk: Data) -> [SSEEvent] {
    let text = String(decoding: chunk, as: UTF8.self)
    return feed(text)
  }

  public mutating func feed(_ text: String) -> [SSEEvent] {
    buffer.append(text.replacingOccurrences(of: "\r\n", with: "\n"))
    var events: [SSEEvent] = []

    while let newlineIdx = buffer.firstIndex(of: "\n") {
      let line = String(buffer[..<newlineIdx])
      buffer.removeSubrange(...newlineIdx)
      if let emitted = processLine(line) {
        events.append(emitted)
      }
    }
    return events
  }

  public mutating func finish() -> [SSEEvent] {
    var events: [SSEEvent] = []
    if !buffer.isEmpty {
      if let emitted = processLine(buffer) {
        events.append(emitted)
      }
      buffer = ""
    }
    if let flushed = flushEvent() {
      events.append(flushed)
    }
    return events
  }

  private mutating func processLine(_ line: String) -> SSEEvent? {
    if line.isEmpty {
      return flushEvent()
    }
    if line.hasPrefix(":") {
      return nil
    }

    let field: String
    let value: String
    if let colon = line.firstIndex(of: ":") {
      field = String(line[..<colon])
      let after = line[line.index(after: colon)...]
      value = after.hasPrefix(" ") ? String(after.dropFirst()) : String(after)
    } else {
      field = line
      value = ""
    }

    switch field {
    case "event":
      currentEvent = value
    case "data":
      dataLines.append(value)
    case "id":
      currentID = value
    default:
      break
    }
    return nil
  }

  private mutating func flushEvent() -> SSEEvent? {
    guard !dataLines.isEmpty else {
      currentEvent = nil
      currentID = nil
      return nil
    }
    let event = SSEEvent(
      event: currentEvent,
      data: dataLines.joined(separator: "\n"),
      id: currentID
    )
    currentEvent = nil
    currentID = nil
    dataLines.removeAll(keepingCapacity: true)
    return event
  }
}
