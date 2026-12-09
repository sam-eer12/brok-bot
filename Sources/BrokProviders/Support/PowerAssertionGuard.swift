import Foundation
import IOKit.pwr_mgt

/// Holds an optional `IOPMAssertion` to keep the Mac awake while plugged in
/// and active scheduled routines or background tasks are running.
public final class PowerAssertionGuard {
  private var assertionID: IOPMAssertionID = 0
  private var isHolding = false

  public init() {}

  public func acquire(reason: String = "Brok Bot active scheduled or background task") -> Bool {
    guard !isHolding else { return true }
    var id: IOPMAssertionID = 0
    let result = IOPMAssertionCreateWithName(
      kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
      IOPMAssertionLevel(kIOPMAssertionLevelOn),
      reason as CFString,
      &id
    )
    if result == kIOReturnSuccess {
      assertionID = id
      isHolding = true
      return true
    }
    return false
  }

  public func release() {
    guard isHolding else { return }
    IOPMAssertionRelease(assertionID)
    assertionID = 0
    isHolding = false
  }

  deinit {
    if isHolding {
      IOPMAssertionRelease(assertionID)
    }
  }
}
