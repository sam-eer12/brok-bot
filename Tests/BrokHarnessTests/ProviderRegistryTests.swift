import BrokCore
import Foundation
import Testing
@testable import BrokKit

/// The app and its engines read one provider list (BrokCore's), with the Responses wire beside
/// Chat Completions and Anthropic Messages, and saved connections keep their ids and wire names.
@Suite("One provider registry: shared table, Responses wire, saved names")
struct ProviderRegistryTests {
  @Test("BrokKit's ProviderTable is BrokCore's, with the Responses row and the built-in row")
  func oneTable() throws {
    #expect(BrokKit.ProviderTable.entries == BrokCore.ProviderTable.entries)
    #expect(Set(ProviderTable.entries.map(\.id)).count == ProviderTable.entries.count, "Row ids are unique")

    let responses = try #require(ProviderTable.entry(id: "openai-responses"))
    #expect(responses.wire == .openaiResponses && responses.catalogID == "openai")
    #expect(ProviderTable.entry(id: "openai")?.wire == .openaiChat)
    #expect(ProviderTable.entry(id: "anthropic")?.wire == .anthropicMessages)
    #expect(ProviderTable.entry(id: "custom-anthropic")?.wire == .anthropicMessages)

    // The built-in model's row is the one BuiltInModel names.
    let builtIn = try #require(ProviderTable.entry(id: BuiltInModel.connectionID))
    #expect(builtIn.name == BuiltInModel.name && builtIn.baseURL == BuiltInModel.baseURL)
    #expect(builtIn.localPort == BuiltInModel.port && builtIn.keyless && builtIn.section == .local)
  }

  @Test("Every id a saved connection may carry is still a row")
  func savedIDsStay() {
    // Ids live in providers.json, the Keychain account and model ids (`brok-<id>/<model>`).
    let saved = [
      "anthropic", "openai", "google", "xai", "mistral", "deepseek", "meta", "perplexity", "qwen", "moonshot", "zhipu",
      "minimax", "stepfun", "xiaomi", "arcee", "ai21", "upstage", "groq", "cerebras", "together", "fireworks", "sambanova",
      "deepinfra", "nebius", "novita", "siliconflow", "baseten", "nvidia", "chutes", "inception", "friendli", "openrouter",
      "cohere", "vercel", "requesty", "huggingface", "helicone", "poe", "nanogpt", "aimlapi", "azure", "bedrock", "vertex",
      "digitalocean", "scaleway", "ovhcloud", "builtin", "ollama", "lmstudio", "llamacpp", "vllm", "jan", "cliproxyapi",
      "custom-openai", "custom-anthropic",
    ]
    let ids = Set(ProviderTable.entries.map(\.id))
    #expect(saved.filter { !ids.contains($0) }.isEmpty)
  }

  @Test("Wires read old and new names and write the names older versions read")
  func wireNames() throws {
    let decoder = JSONDecoder()
    func wire(_ name: String) throws -> ProviderWire { try decoder.decode(ProviderWire.self, from: Data("\"\(name)\"".utf8)) }
    #expect(try wire("openai") == .openaiChat)
    #expect(try wire("anthropic") == .anthropicMessages)
    #expect(try wire("openaiChat") == .openaiChat)
    #expect(try wire("anthropicMessages") == .anthropicMessages)
    #expect(try wire("openaiResponses") == .openaiResponses)
    #expect(throws: DecodingError.self) { try wire("smoke-signals") }

    let encoded = try JSONEncoder().encode([ProviderWire.openaiChat, .openaiResponses, .anthropicMessages])
    #expect(String(decoding: encoded, as: UTF8.self) == #"["openai","openaiResponses","anthropic"]"#)

    // A providers.json an earlier version wrote still loads.
    let old = #"{"connections":[{"id":"openai","name":"OpenAI","wire":"openai","baseURL":"https://api.openai.com/v1","keyless":false,"models":["gpt-5"],"enabled":true},{"id":"anthropic","name":"Anthropic","wire":"anthropic","baseURL":"https://api.anthropic.com","keyless":false,"models":["claude-sonnet-4-5"],"enabled":true}]}"#
    let loaded = try decoder.decode(ProviderConnections.self, from: Data(old.utf8))
    #expect(loaded.connections.map(\.wire) == [.openaiChat, .anthropicMessages])
  }

  @Test("A Responses connection runs in Brok only: OpenCode's config leaves it out, its model ids find it")
  func responsesRouting() throws {
    let chatRow = try #require(ProviderTable.entry(id: "openai"))
    let responsesRow = try #require(ProviderTable.entry(id: "openai-responses"))
    let chat = ProviderConnection(entry: chatRow, baseURL: chatRow.baseURL, models: ["gpt-5"])
    let responses = ProviderConnection(entry: responsesRow, baseURL: responsesRow.baseURL, models: ["gpt-5"])
    #expect(chat.openCodeID != responses.openCodeID && chat.keyVariable != responses.keyVariable)

    let block = ProviderRun.openCodeProviders([chat, responses])
    #expect(block.keys.sorted() == [chat.openCodeID])

    let id = responses.openCodeID + "/gpt-5"
    #expect(ProviderRun.connection(forModel: id, wire: .openaiResponses, in: [chat, responses])?.id == "openai-responses")
    #expect(ProviderRun.connection(forModel: id, wire: .openaiChat, in: [chat, responses]) == nil)
    #expect(ProviderRun.cliModel(id, of: responses) == "gpt-5")

    // Model lists: a Responses row lists like OpenAI; Anthropic keeps its own path and headers.
    let openAIList = try #require(ProviderAPI.modelsRequest(baseURL: responses.baseURL, wire: .openaiResponses, key: "k", timeout: 1))
    #expect(openAIList.url?.absoluteString == "https://api.openai.com/v1/models")
    let anthropicList = try #require(ProviderAPI.modelsRequest(baseURL: "https://api.anthropic.com/v1", wire: .anthropicMessages, key: "k", timeout: 1))
    #expect(anthropicList.url?.absoluteString == "https://api.anthropic.com/v1/models?limit=1000")
    #expect(anthropicList.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
  }
}
