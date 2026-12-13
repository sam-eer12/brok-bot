import BrokCore
import Foundation

/// How a provider's models are reached: OpenAI Chat Completions (through OpenCode or in-process),
/// the OpenAI Responses API (in-process only), or Anthropic Messages (through Claude Code or
/// in-process). BrokCore owns the enum; saved connections keep their old "openai"/"anthropic" names.
public typealias ProviderWire = BrokCore.ProviderWire

/// The picker's and Settings' grouping, in display order. `more` is every models.dev provider with
/// an https OpenAI-compatible address that is not hand-listed.
public typealias ProviderSection = BrokCore.ProviderSection

/// An extra input a provider's address needs. The value lands inside a host name or a path, so it
/// is held to `ProviderEntry.safeValue`.
public typealias ProviderField = BrokCore.ProviderField

/// One provider Brok can connect: public facts only (its name, public API address, where to get
/// a key). Saved connections live in ProviderConnection; keys only in Keychain.
public typealias ProviderEntry = BrokCore.ProviderEntry

/// The one provider list (BrokCore's), plus the models.dev rows that are not hand-listed.
public typealias ProviderTable = BrokCore.ProviderTable

extension BrokCore.ProviderTable {
  static let morePrefix = "catalog:"

  /// The hand list plus `more`: every catalog provider not hand-listed whose address is https and
  /// OpenAI-compatible. Its key page is the provider's docs link.
  public static func all(_ catalog: ModelCatalog) -> [ProviderEntry] {
    let listed = Set(entries.compactMap(\.catalogID))
    let more = catalog.providers.compactMap { id, provider -> ProviderEntry? in
      guard !listed.contains(id), provider.npm == "@ai-sdk/openai-compatible", let api = provider.api,
        ProviderAddress.syntax(api, place: .cloud) == nil
      else { return nil }
      return ProviderEntry(morePrefix + id, provider.name, .more, api.hasSuffix("/") ? String(api.dropLast()) : api,
                           catalog: id, key: provider.doc)
    }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    return entries + more
  }
  /// A hand-listed entry, or a `more` one from the catalog.
  public static func find(_ id: String, catalog: ModelCatalog) -> ProviderEntry? {
    entries.first { $0.id == id } ?? (id.hasPrefix(morePrefix) ? all(catalog).first { $0.id == id } : nil)
  }
}
