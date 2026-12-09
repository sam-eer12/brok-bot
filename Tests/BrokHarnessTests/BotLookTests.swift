import Foundation
import Testing
@testable import BrokKit

@Suite("Bot looks: shapes, colours and the main bot")
struct BotLookTests {
  @Test("The picker offers 13 shapes and 12 colours, starting on a gray round bot")
  func catalogue() {
    #expect(BotLook.shapes.count == 13)
    #expect(Set(BotLook.shapes).count == 13)
    #expect(BotLook.colours.count == 12)
    #expect(Set(BotLook.colours.map(\.key)).count == 12)
    #expect(BotLook.shapes.allSatisfy { BotLook.shapeNames[$0] != nil })
    #expect(BotLook.isShape(BotLook.defaultShape))
    #expect(BotLook.colour(BotLook.defaultColour)?.name == "Gray")
  }

  @Test("A bot with no shape of its own keeps the same one, picked from its id")
  func stableFallbackShape() {
    let first = BotLook.shape(stored: nil, id: "assistant-123")
    #expect(BotLook.shapes.contains(first))
    #expect(BotLook.shape(stored: nil, id: "assistant-123") == first)
    #expect(BotLook.shape(stored: "pill", id: "assistant-123") == "pill")
    #expect(BotLook.shape(stored: "not-a-shape", id: "assistant-123") == first)
  }

  @Test("Bot colours are stored keys, never confused with the older tint names")
  func colourKeys() {
    #expect(AssistantColour.key("bot-red") == "bot-red")
    // "red" was an earlier build's name for rose; it still reads that way.
    #expect(AssistantColour.key("red") == "rose")
    #expect(AssistantColour.key("bot-chartreuse") == nil)
    #expect(ThemeTokens.dark.assistantTint("bot-blue") == 0x3E84F2)
    #expect(ThemeTokens.dark.assistantTint("sky") == 0x5EB1FF)
  }

  @Test("Changing a bot's look changes only that bot, and refuses unknown keys")
  func settingLook() throws {
    let team = RelayTeam(
      profiles: [RelayProfile(id: RelayTeam.mainID, name: RelayTeam.mainName), RelayProfile(id: "b", name: "Scout")],
      activeID: RelayTeam.mainID)
    let next = try #require(team.settingLook("b", shape: "hexagon", colour: "bot-teal"))
    #expect(next.profiles[1].shape == "hexagon")
    #expect(next.profiles[1].colour == "bot-teal")
    #expect(next.profiles[0] == team.profiles[0])
    #expect(next.settingLook("b", shape: "hexagon", colour: "bot-teal") == nil)
    #expect(team.settingLook("b", shape: "spiral", colour: nil) == nil)
    #expect(team.settingLook("b", shape: nil, colour: "plaid") == nil)
    #expect(team.settingLook("missing", shape: "round", colour: nil) == nil)
  }

  @Test("A roster saved before shapes decodes, and a shape no build knows is dropped")
  func decoding() throws {
    let old = #"{"id":"b","name":"Scout","createdAt":0,"colour":"sky"}"#
    let decoded = try JSONDecoder().decode(RelayProfile.self, from: Data(old.utf8))
    #expect(decoded.shape == nil)
    #expect(decoded.colour == "sky")
    let future = #"{"id":"b","name":"Scout","createdAt":0,"shape":"dodecahedron"}"#
    #expect(try JSONDecoder().decode(RelayProfile.self, from: Data(future.utf8)).shape == nil)
    var made = RelayProfile(id: "c", name: "Writer", colour: "bot-pink", shape: "drop")
    made.createdAt = Date(timeIntervalSince1970: 0)
    let round = try JSONDecoder().decode(RelayProfile.self, from: JSONEncoder().encode(made))
    #expect(round.shape == "drop")
    #expect(round.colour == "bot-pink")
  }

  @Test("The main bot every install starts with is Babbage")
  func mainBot() {
    #expect(RelayTeam.mainName == "Babbage")
    #expect(RelayTeam.fresh().profiles.first?.name == "Babbage")
  }
}
