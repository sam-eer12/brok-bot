import Foundation

/// The model picker's mode (the model under the message bar). Multimodal, the default, lists only
/// models that take pictures as well as words, so the images and files sent with a message reach
/// the model; All models lists every one. Across every provider the person connected, a model is
/// left out only when it is known to take text alone: the model catalog says it takes no pictures,
/// or it is one of Brok's own built-in models. One whose inputs nobody published stays listed.
public enum ModelModality: String, CaseIterable, Sendable {
  case multimodal, all

  public static let key = "brok.models.modality"
  public static let fallback: ModelModality = .multimodal

  public var label: String { self == .multimodal ? "Multimodal" : "All models" }

  /// Known to take text only.
  public static func textOnly(_ model: HarnessModel) -> Bool {
    if BuiltInModel.model(model.id) != nil { return true }
    return model.facts.map { !$0.vision } ?? false
  }
  /// This mode lists `model`.
  public func lists(_ model: HarnessModel) -> Bool { self == .all || !Self.textOnly(model) }
  /// The saved mode, the default when nothing (or nothing known) is saved.
  public static func saved(_ raw: String?) -> ModelModality { raw.flatMap(ModelModality.init(rawValue:)) ?? fallback }
}
