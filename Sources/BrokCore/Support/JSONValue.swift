import Foundation

/// A Sendable, Codable, deterministic JSON value used across tool payloads,
/// approval hashing, and runtime wire events.
public enum JSONValue: Sendable, Codable, Equatable, Hashable {
  case null
  case bool(Bool)
  case int(Int64)
  case double(Double)
  case string(String)
  case array([JSONValue])
  case object([String: JSONValue])

  public init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    if container.decodeNil() {
      self = .null
    } else if let bool = try? container.decode(Bool.self) {
      self = .bool(bool)
    } else if let int = try? container.decode(Int64.self) {
      self = .int(int)
    } else if let double = try? container.decode(Double.self) {
      self = .double(double)
    } else if let string = try? container.decode(String.self) {
      self = .string(string)
    } else if let array = try? container.decode([JSONValue].self) {
      self = .array(array)
    } else if let object = try? container.decode([String: JSONValue].self) {
      self = .object(object)
    } else {
      throw DecodingError.dataCorruptedError(
        in: container,
        debugDescription: "Unsupported JSON value"
      )
    }
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .null:
      try container.encodeNil()
    case .bool(let value):
      try container.encode(value)
    case .int(let value):
      try container.encode(value)
    case .double(let value):
      try container.encode(value)
    case .string(let value):
      try container.encode(value)
    case .array(let value):
      try container.encode(value)
    case .object(let value):
      try container.encode(value)
    }
  }

  public var stringValue: String? {
    if case .string(let value) = self { return value }
    return nil
  }

  public var intValue: Int64? {
    if case .int(let value) = self { return value }
    return nil
  }

  public var doubleValue: Double? {
    switch self {
    case .double(let value): return value
    case .int(let value): return Double(value)
    default: return nil
    }
  }

  public var boolValue: Bool? {
    if case .bool(let value) = self { return value }
    return nil
  }

  public var arrayValue: [JSONValue]? {
    if case .array(let value) = self { return value }
    return nil
  }

  public var objectValue: [String: JSONValue]? {
    if case .object(let value) = self { return value }
    return nil
  }

  /// Converts a Foundation JSON object (`Any`) into `JSONValue`.
  public static func fromFoundation(_ any: Any) -> JSONValue? {
    switch any {
    case is NSNull:
      return .null
    case let number as NSNumber:
      // NSNumber wraps booleans via CFBooleanGetTypeID; distinguish bool from number cleanly.
      if CFGetTypeID(number) == CFBooleanGetTypeID() {
        return .bool(number.boolValue)
      }
      let objCType = String(cString: number.objCType)
      if objCType == "d" || objCType == "f" {
        return .double(number.doubleValue)
      }
      return .int(number.int64Value)
    case let str as String:
      return .string(str)
    case let arr as [Any]:
      return .array(arr.compactMap { fromFoundation($0) })
    case let dict as [String: Any]:
      var out: [String: JSONValue] = [:]
      out.reserveCapacity(dict.count)
      for (key, val) in dict {
        if let mapped = fromFoundation(val) {
          out[key] = mapped
        }
      }
      return .object(out)
    default:
      return nil
    }
  }

  /// Converts back to Foundation objects for `JSONSerialization` interop.
  public func toFoundation() -> Any {
    switch self {
    case .null: return NSNull()
    case .bool(let value): return value
    case .int(let value): return value
    case .double(let value): return value
    case .string(let value): return value
    case .array(let value): return value.map { $0.toFoundation() }
    case .object(let value):
      var dict: [String: Any] = [:]
      dict.reserveCapacity(value.count)
      for (key, val) in value {
        dict[key] = val.toFoundation()
      }
      return dict
    }
  }

  /// Produces a deterministic, sorted-key compact JSON representation for cryptographic hashing.
  public func canonicalJSONString() throws -> String {
    var output = ""
    try appendCanonical(into: &output)
    return output
  }

  private func appendCanonical(into out: inout String) throws {
    switch self {
    case .null:
      out.append("null")
    case .bool(let value):
      out.append(value ? "true" : "false")
    case .int(let value):
      out.append(String(value))
    case .double(let value):
      guard value.isFinite else {
        throw EncodingError.invalidValue(
          value,
          .init(codingPath: [], debugDescription: "Non-finite floating point value in canonical JSON")
        )
      }
      if value.rounded(.towardZero) == value, value >= Double(Int64.min), value <= Double(Int64.max) {
        out.append(String(Int64(value)))
      } else {
        out.append(String(value))
      }
    case .string(let value):
      out.append(Self.escapeString(value))
    case .array(let items):
      out.append("[")
      for (idx, item) in items.enumerated() {
        if idx > 0 { out.append(",") }
        try item.appendCanonical(into: &out)
      }
      out.append("]")
    case .object(let dict):
      out.append("{")
      for (idx, key) in dict.keys.sorted().enumerated() {
        if idx > 0 { out.append(",") }
        out.append(Self.escapeString(key))
        out.append(":")
        try dict[key]!.appendCanonical(into: &out)
      }
      out.append("}")
    }
  }

  private static func escapeString(_ string: String) -> String {
    var out = "\""
    out.reserveCapacity(string.count + 2)
    for scalar in string.unicodeScalars {
      switch scalar.value {
      case 0x22: out.append("\\\"")
      case 0x5C: out.append("\\\\")
      case 0x08: out.append("\\b")
      case 0x0C: out.append("\\f")
      case 0x0A: out.append("\\n")
      case 0x0D: out.append("\\r")
      case 0x09: out.append("\\t")
      case 0x00..<0x20:
        out.append(String(format: "\\u%04x", scalar.value))
      default:
        out.unicodeScalars.append(scalar)
      }
    }
    out.append("\"")
    return out
  }
}

extension JSONValue: ExpressibleByStringLiteral {
  public init(stringLiteral value: String) { self = .string(value) }
}

extension JSONValue: ExpressibleByIntegerLiteral {
  public init(integerLiteral value: Int64) { self = .int(value) }
}

extension JSONValue: ExpressibleByFloatLiteral {
  public init(floatLiteral value: Double) { self = .double(value) }
}

extension JSONValue: ExpressibleByBooleanLiteral {
  public init(booleanLiteral value: Bool) { self = .bool(value) }
}

extension JSONValue: ExpressibleByArrayLiteral {
  public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
}

extension JSONValue: ExpressibleByDictionaryLiteral {
  public init(dictionaryLiteral elements: (String, JSONValue)...) {
    var dict: [String: JSONValue] = [:]
    for (k, v) in elements { dict[k] = v }
    self = .object(dict)
  }
}
