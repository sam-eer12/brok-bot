import Foundation

public extension String {
  /// A host without a leading `www.`.
  var withoutWWW: String { hasPrefix("www.") ? String(dropFirst(4)) : self }
}
