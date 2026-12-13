import BrokKit
import Foundation

/// Shared limits, error redaction, and image encoding used by both OpenAI-compatible
/// (`DirectHTTPSession`) and Anthropic (`AnthropicDirectSession`) Brok Native sessions.
enum DirectHTTPShared {
  static let idleSeconds = 120
  static let maxRounds = 64
  static let maxToolCalls = 200
  static let maxRequestBytes = 32_000_000
  static let maxImages = 3
  static let maxImageBytes = 8_000_000

  struct EncodedImage {
    let mimeType: String
    let base64: String
  }

  /// Validates and encodes up to 3 attached images (8 MB each) for direct HTTP turns.
  static func loadImages(_ urls: [URL], allowed: Bool) throws -> [EncodedImage] {
    guard !urls.isEmpty else { return [] }
    guard allowed, urls.count <= maxImages else {
      throw DirectHTTPError.invalid("This model or connection cannot take these images.")
    }
    return try urls.map { url in
      let data = try Data(contentsOf: url, options: .mappedIfSafe)
      guard data.count <= maxImageBytes else {
        throw DirectHTTPError.invalid("The attached image is too large.")
      }
      let mime = data.starts(with: [0xff, 0xd8]) ? "image/jpeg" : "image/png"
      return EncodedImage(mimeType: mime, base64: data.base64EncodedString())
    }
  }

  /// The host's own words for a refused request, short and with secrets removed.
  static func detail(_ body: Data, hiding secret: String) -> String {
    var said = String(decoding: body, as: UTF8.self)
    if let frame = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
      let error = frame["error"]
      said = (error as? [String: Any])?["message"] as? String ?? error as? String ?? frame["message"] as? String
        ?? (frame["message"] as? [String: Any])?["detail"] as? String ?? frame["detail"] as? String
        ?? (frame["detail"] as? [[String: Any]])?.map {
          "\(($0["loc"] as? [Any] ?? []).map { "\($0)" }.joined(separator: ".")) \($0["msg"] as? String ?? "")"
        }.joined(separator: "; ") ?? ""
    } else if said.contains("<html") || said.contains("<!DOCTYPE") {
      said = ""
    }
    if !secret.isEmpty { said = said.replacingOccurrences(of: secret, with: "[key]") }
    said = said.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return AgentPrivacy.redact(said, limit: 300)
  }
}
