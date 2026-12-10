import CryptoKit
import Foundation

/// How a bot looks: one of 13 shapes and one of 12 colours, chosen when it is made (the Create new
/// Bot sheet) and changed any time after. The shell draws the shapes (BotFace.swift); this is
/// the catalogue and the stored keys. The main bot (Babbage) has its own character instead.
public enum BotLook {
  /// The shapes, in the picker's order. Stored in `RelayProfile.shape`.
  public static let shapes: [String] = [
    "round", "cloud", "diamond", "sparkle", "clover",
    "blob", "flower", "drop", "pill", "triangle",
    "pentagon", "burst", "hexagon",
  ]
  public static let shapeNames: [String: String] = [
    "round": "Round", "cloud": "Cloud", "diamond": "Diamond", "sparkle": "Sparkle", "clover": "Clover",
    "blob": "Blob", "flower": "Flower", "drop": "Drop", "pill": "Pill", "triangle": "Triangle",
    "pentagon": "Pentagon", "burst": "Burst", "hexagon": "Hexagon",
  ]

  public struct Colour: Equatable, Sendable {
    public let key: String
    public let name: String
    public let rgb: UInt32
  }
  /// The colours, in the picker's order (two rows of six). Stored in `RelayProfile.colour` with a
  /// `bot-` prefix, so they never collide with the older tint names (`AssistantColour`).
  public static let colours: [Colour] = [
    Colour(key: "bot-white", name: "White", rgb: 0xF4F4F2),
    Colour(key: "bot-brown", name: "Brown", rgb: 0x9C6D43),
    Colour(key: "bot-red", name: "Red", rgb: 0xE5484D),
    Colour(key: "bot-orange", name: "Orange", rgb: 0xEC7536),
    Colour(key: "bot-amber", name: "Amber", rgb: 0xEE9D3B),
    Colour(key: "bot-yellow", name: "Yellow", rgb: 0xF6D348),
    Colour(key: "bot-green", name: "Green", rgb: 0x5BC27A),
    Colour(key: "bot-teal", name: "Teal", rgb: 0x4FB7A8),
    Colour(key: "bot-blue", name: "Blue", rgb: 0x3E84F2),
    Colour(key: "bot-purple", name: "Purple", rgb: 0x8C5CF5),
    Colour(key: "bot-pink", name: "Pink", rgb: 0xE54CA0),
    Colour(key: "bot-gray", name: "Gray", rgb: 0x7E7E7E),
  ]
  /// The new bot sheet's starting choices.
  public static let defaultShape = "round"
  public static let defaultColour = "bot-gray"

  public static func colour(_ key: String?) -> Colour? {
    guard let key else { return nil }
    return colours.first { $0.key == key }
  }
  public static func isShape(_ key: String?) -> Bool { key.map(shapes.contains) ?? false }

  /// A bot's shape: its own choice, else one picked from its id, so a bot made before shapes
  /// existed keeps the same one on every launch.
  public static func shape(stored: String?, id: String) -> String {
    if let stored, shapes.contains(stored) { return stored }
    let digest = SHA256.hash(data: Data(id.utf8))
    let first = digest.first(where: { _ in true }) ?? 0
    return shapes[Int(first) % shapes.count]
  }
}

extension RelayTeam {
  /// The team with one bot's look changed; nil when the bot is gone, a key is unknown, or
  /// nothing changed.
  public func settingLook(_ id: String, shape: String?, colour: String?) -> RelayTeam? {
    guard let index = profiles.firstIndex(where: { $0.id == id }) else { return nil }
    if let shape, !BotLook.isShape(shape) { return nil }
    if let colour, AssistantColour.key(colour) == nil { return nil }
    var next = self
    if let shape { next.profiles[index].shape = shape }
    if let colour { next.profiles[index].colour = colour }
    return next == self ? nil : next
  }
}
