import Foundation

/// A value handed from one task to another that only one side uses at a time: a Foundation JSON
/// value (`[String: Any]`, `[[String: Any]]`) coming back out of `Task.detached`, or the closure
/// a detached exchange runs once. `Any` and plain closures are not `Sendable`, but such JSON is
/// built from immutable Foundation objects, and the sender never touches a handed-off value
/// again, so the hand-off is safe. Wrap only a value the sender is done with.
public struct TaskHandoff<Value>: @unchecked Sendable {
  public let value: Value
  public init(_ value: Value) { self.value = value }
}
