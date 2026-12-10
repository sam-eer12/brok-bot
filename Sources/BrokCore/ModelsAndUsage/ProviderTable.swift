import Foundation

/// Wire protocol used by `BrokDirectEngine`.
public enum ProviderWire: String, Codable, Sendable, Equatable {
  case openaiChat
  case openaiResponses
  case anthropicMessages
}

public enum ProviderSection: String, Codable, CaseIterable, Sendable, Equatable {
  case major, open, fast, router, enterprise, local, custom, more
}

public enum ProviderField: String, Codable, Sendable, Equatable, Hashable {
  case baseURL, resource, region, project, location
}

/// Shared URL template validation and interpolation for provider base addresses.
public enum ProviderAddressTemplate {
  /// Validates host/path interpolation segments so field values cannot inject URL paths or queries.
  public static func safeValue(_ value: String) -> Bool {
    value.range(of: "^[A-Za-z0-9][A-Za-z0-9._-]{0,62}$", options: .regularExpression) != nil
  }

  /// Resolves a base URL template with interpolated fields or a custom `baseURL` override.
  public static func resolve(
    baseURL: String,
    fields: [ProviderField],
    values: [ProviderField: String] = [:]
  ) -> String? {
    if let typed = values[.baseURL]?.trimmingCharacters(in: .whitespacesAndNewlines),
       !typed.isEmpty,
       fields.contains(.baseURL)
    {
      return typed.hasSuffix("/") ? String(typed.dropLast()) : typed
    }
    guard !baseURL.isEmpty else { return nil }
    var url = baseURL
    for field in fields where field != .baseURL {
      guard let value = values[field], safeValue(value) else { return nil }
      url = url.replacingOccurrences(of: "{\(field.rawValue)}", with: value)
    }
    return url.contains("{") ? nil : url
  }
}

public struct ProviderEntry: Codable, Equatable, Identifiable, Sendable {
  public var id: String
  public var name: String
  public var section: ProviderSection
  public var wire: ProviderWire
  public var baseURL: String
  public var fields: [ProviderField]
  public var catalogID: String?
  public var keyPage: String?
  public var keyless: Bool
  public var localPort: Int?
  public var lists: Bool
  public var note: String?

  public init(
    _ id: String,
    _ name: String,
    _ section: ProviderSection,
    _ baseURL: String,
    wire: ProviderWire = .openaiChat,
    fields: [ProviderField] = [],
    catalog: String? = nil,
    key: String? = nil,
    keyless: Bool = false,
    port: Int? = nil,
    lists: Bool = true,
    note: String? = nil
  ) {
    self.id = id
    self.name = name
    self.section = section
    self.wire = wire
    self.baseURL = baseURL
    self.fields = fields
    self.catalogID = catalog
    self.keyPage = key
    self.keyless = keyless
    self.localPort = port
    self.lists = lists
    self.note = note
  }

  /// Validates host/path interpolation segments so field values cannot inject URL paths or queries.
  public static func safeValue(_ value: String) -> Bool {
    ProviderAddressTemplate.safeValue(value)
  }

  /// Resolves the final base URL with interpolated fields or a custom `baseURL` override.
  public func address(_ values: [ProviderField: String] = [:]) -> String? {
    ProviderAddressTemplate.resolve(baseURL: baseURL, fields: fields, values: values)
  }
}

public struct ProviderConnection: Codable, Equatable, Identifiable, Sendable {
  public var id: String
  public var providerID: String
  public var displayName: String
  public var wire: ProviderWire
  public var baseURL: String
  public var fieldValues: [ProviderField: String]
  public var toolsEnabled: Bool

  public init(
    id: String,
    providerID: String,
    displayName: String,
    wire: ProviderWire,
    baseURL: String,
    fieldValues: [ProviderField: String] = [:],
    toolsEnabled: Bool = true
  ) {
    self.id = id
    self.providerID = providerID
    self.displayName = displayName
    self.wire = wire
    self.baseURL = baseURL
    self.fieldValues = fieldValues
    self.toolsEnabled = toolsEnabled
  }
}

public enum ProviderTable {
  /// Full 50+ BYOK & local provider registry uniting Nod and Serein.
  public static let entries: [ProviderEntry] = [
    // Major
    .init("anthropic", "Anthropic", .major, "https://api.anthropic.com", wire: .anthropicMessages, catalog: "anthropic", key: "https://console.anthropic.com/settings/keys"),
    .init("openai", "OpenAI", .major, "https://api.openai.com/v1", wire: .openaiChat, catalog: "openai", key: "https://platform.openai.com/api-keys"),
    .init("openai-responses", "OpenAI Responses", .major, "https://api.openai.com/v1", wire: .openaiResponses, catalog: "openai", key: "https://platform.openai.com/api-keys"),
    .init("google", "Google Gemini", .major, "https://generativelanguage.googleapis.com/v1beta/openai", catalog: "google", key: "https://aistudio.google.com/apikey"),
    .init("xai", "xAI Grok", .major, "https://api.x.ai/v1", catalog: "xai", key: "https://console.x.ai"),
    .init("mistral", "Mistral", .major, "https://api.mistral.ai/v1", catalog: "mistral", key: "https://console.mistral.ai/api-keys"),
    .init("deepseek", "DeepSeek", .major, "https://api.deepseek.com/v1", catalog: "deepseek", key: "https://platform.deepseek.com/api_keys"),
    .init("meta", "Meta Llama", .major, "https://api.meta.ai/v1", catalog: "meta", key: "https://llama.developer.meta.com"),
    .init("perplexity", "Perplexity", .major, "https://api.perplexity.ai", key: "https://www.perplexity.ai/settings/api", lists: false),

    // Open-weight & regional cloud providers
    .init("qwen", "Qwen", .open, "https://dashscope-intl.aliyuncs.com/compatible-mode/v1", catalog: "alibaba", key: "https://modelstudio.console.alibabacloud.com"),
    .init("moonshotai", "Moonshot Kimi", .open, "https://api.moonshot.ai/v1", catalog: "moonshotai", key: "https://platform.moonshot.ai/console/api-keys"),
    .init("moonshotai-cn", "Moonshot Kimi (CN)", .open, "https://api.moonshot.cn/v1", catalog: "moonshotai-cn", key: "https://platform.moonshot.cn/console/api-keys"),
    .init("kimi-coding", "Kimi Coding", .open, "https://api.kimi.com/coding/v1", catalog: "kimi-coding"),
    .init("zai", "Zhipu GLM", .open, "https://api.z.ai/api/paas/v4", catalog: "zai", key: "https://z.ai/manage-apikey/apikey-list"),
    .init("zai-coding-cn", "Zhipu GLM Coding (CN)", .open, "https://open.bigmodel.cn/api/coding/paas/v4", catalog: "zai-coding-cn"),
    .init("minimax", "MiniMax", .open, "https://api.minimax.io/v1", catalog: "minimax", key: "https://platform.minimax.io", lists: false),
    .init("minimax-cn", "MiniMax (CN)", .open, "https://api.minimaxi.com/v1", catalog: "minimax-cn", lists: false),
    .init("stepfun", "StepFun", .open, "https://api.stepfun.ai/v1", catalog: "stepfun", key: "https://platform.stepfun.ai"),
    .init("xiaomi", "Xiaomi MiMo", .open, "https://api.xiaomimimo.com/v1", catalog: "xiaomi", key: "https://platform.xiaomimimo.com"),
    .init("ant-ling", "Ant Ling", .open, "https://api.antling.ai/v1", catalog: "ant-ling"),
    .init("arcee", "Arcee", .open, "https://api.arcee.ai/api/v1", catalog: "arcee", key: "https://chat.arcee.ai"),
    .init("ai21", "AI21 Labs", .open, "https://api.ai21.com/studio/v1", catalog: "ai21", key: "https://studio.ai21.com/account/api-key", lists: false),
    .init("upstage", "Upstage Solar", .open, "https://api.upstage.ai/v1/solar", catalog: "upstage", key: "https://console.upstage.ai/api-keys", lists: false),

    // Fast inference clouds
    .init("groq", "Groq", .fast, "https://api.groq.com/openai/v1", catalog: "groq", key: "https://console.groq.com/keys"),
    .init("cerebras", "Cerebras", .fast, "https://api.cerebras.ai/v1", catalog: "cerebras", key: "https://cloud.cerebras.ai"),
    .init("together", "Together AI", .fast, "https://api.together.xyz/v1", catalog: "togetherai", key: "https://api.together.ai/settings/api-keys"),
    .init("fireworks", "Fireworks AI", .fast, "https://api.fireworks.ai/inference/v1", catalog: "fireworks-ai", key: "https://fireworks.ai/account/api-keys"),
    .init("sambanova", "SambaNova", .fast, "https://api.sambanova.ai/v1", catalog: "sambanova", key: "https://cloud.sambanova.ai/apis"),
    .init("deepinfra", "DeepInfra", .fast, "https://api.deepinfra.com/v1/openai", catalog: "deepinfra", key: "https://deepinfra.com/dash/api_keys"),
    .init("nebius", "Nebius", .fast, "https://api.tokenfactory.nebius.com/v1", catalog: "nebius", key: "https://tokenfactory.nebius.com"),
    .init("novita", "Novita AI", .fast, "https://api.novita.ai/openai", catalog: "novita-ai", key: "https://novita.ai/settings/key-management"),
    .init("siliconflow", "SiliconFlow", .fast, "https://api.siliconflow.com/v1", catalog: "siliconflow", key: "https://cloud.siliconflow.com/account/ak"),
    .init("baseten", "Baseten", .fast, "https://inference.baseten.co/v1", catalog: "baseten", key: "https://app.baseten.co/settings/api_keys"),
    .init("nvidia", "NVIDIA NIM", .fast, "https://integrate.api.nvidia.com/v1", catalog: "nvidia", key: "https://build.nvidia.com"),
    .init("chutes", "Chutes", .fast, "https://llm.chutes.ai/v1", catalog: "chutes", key: "https://chutes.ai/app/api"),
    .init("inception", "Inception Mercury", .fast, "https://api.inceptionlabs.ai/v1", catalog: "inception", key: "https://platform.inceptionlabs.ai"),
    .init("friendli", "Friendli", .fast, "https://api.friendli.ai/serverless/v1", catalog: "friendli", key: "https://friendli.ai/suite"),

    // Routers & gateways
    .init("openrouter", "OpenRouter", .router, "https://openrouter.ai/api/v1", catalog: "openrouter", key: "https://openrouter.ai/settings/keys"),
    .init("cohere", "Cohere", .router, "https://api.cohere.ai/compatibility/v1", catalog: "cohere", key: "https://dashboard.cohere.com/api-keys", lists: false),
    .init("vercel-ai-gateway", "Vercel AI Gateway", .router, "https://ai-gateway.vercel.sh/v1", catalog: "vercel", key: "https://vercel.com/dashboard/ai-gateway"),
    .init("cloudflare-ai-gateway", "Cloudflare AI Gateway", .router, "https://gateway.ai.cloudflare.com/v1/{project}/{location}/compat", fields: [.project, .location], catalog: "cloudflare-ai-gateway"),
    .init("cloudflare-workers-ai", "Cloudflare Workers AI", .router, "https://api.cloudflare.com/client/v4/accounts/{project}/ai/v1", fields: [.project], catalog: "cloudflare-workers-ai"),
    .init("requesty", "Requesty", .router, "https://router.requesty.ai/v1", catalog: "requesty", key: "https://app.requesty.ai/api-keys"),
    .init("huggingface", "Hugging Face", .router, "https://router.huggingface.co/v1", catalog: "huggingface", key: "https://huggingface.co/settings/tokens"),
    .init("helicone", "Helicone", .router, "https://ai-gateway.helicone.ai/v1", catalog: "helicone", key: "https://us.helicone.ai/settings/api-keys"),
    .init("poe", "Poe", .router, "https://api.poe.com/v1", catalog: "poe", key: "https://poe.com/api_key"),
    .init("nanogpt", "NanoGPT", .router, "https://nano-gpt.com/api/v1", catalog: "nano-gpt", key: "https://nano-gpt.com/api"),
    .init("aimlapi", "AI/ML API", .router, "https://api.aimlapi.com/v1", catalog: "aimlapi", key: "https://aimlapi.com/app/keys"),
    .init("opencode", "OpenCode Zen", .router, "https://opencode.ai/zen/v1", catalog: "opencode"),

    // Enterprise & sovereign clouds
    .init("azure", "Azure OpenAI", .enterprise, "https://{resource}.openai.azure.com/openai/v1", fields: [.resource], catalog: "azure", key: "https://portal.azure.com", note: "Model IDs are your deployment names."),
    .init("amazon-bedrock", "AWS Bedrock", .enterprise, "https://bedrock-runtime.{region}.amazonaws.com/openai/v1", fields: [.region], catalog: "amazon-bedrock", key: "https://console.aws.amazon.com/bedrock", lists: false, note: "Takes a Bedrock API key."),
    .init("google-vertex", "Google Vertex AI", .enterprise, "https://aiplatform.googleapis.com/v1/projects/{project}/locations/{location}/endpoints/openapi", fields: [.project, .location], catalog: "google-vertex", key: "https://console.cloud.google.com", lists: false),
    .init("digitalocean", "DigitalOcean", .enterprise, "https://inference.do-ai.run/v1", catalog: "digitalocean", key: "https://cloud.digitalocean.com/gen-ai"),
    .init("scaleway", "Scaleway", .enterprise, "https://api.scaleway.ai/v1", catalog: "scaleway", key: "https://console.scaleway.com/iam/api-keys"),
    .init("ovhcloud", "OVHcloud", .enterprise, "https://oai.endpoints.kepler.ai.cloud.ovh.net/v1", catalog: "ovhcloud", key: "https://endpoints.ai.cloud.ovh.net"),
    .init("hostinger", "Hostinger", .enterprise, "https://api.hostinger.com/ai/v1", catalog: "hostinger"),
    .init("radius", "Radius", .enterprise, "https://api.radius.ai/v1", catalog: "radius"),

    // Local OpenAI-compatible servers
    .init("ollama", "Ollama", .local, "http://127.0.0.1:11434/v1", keyless: true, port: 11434),
    .init("lmstudio", "LM Studio", .local, "http://127.0.0.1:1234/v1", catalog: "lmstudio", keyless: true, port: 1234),
    .init("llamacpp", "llama.cpp", .local, "http://127.0.0.1:8080/v1", fields: [.baseURL], keyless: true, port: 8080),
    .init("vllm", "vLLM", .local, "http://127.0.0.1:8000/v1", fields: [.baseURL], keyless: true, port: 8000),
    .init("jan", "Jan", .local, "http://127.0.0.1:1337/v1", keyless: true, port: 1337),

    // Custom endpoints & gateways
    .init("bifrost", "Bifrost Gateway", .custom, "", fields: [.baseURL]),
    .init("custom-openai", "OpenAI-compatible", .custom, "", wire: .openaiChat, fields: [.baseURL]),
    .init("custom-anthropic", "Anthropic-compatible", .custom, "", wire: .anthropicMessages, fields: [.baseURL]),
  ]

  public static func entry(id: String) -> ProviderEntry? {
    entries.first { $0.id == id }
  }
}
