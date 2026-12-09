import Foundation

extension Bundle {
  static var assets: Bundle {
    if let resources = Bundle.main.resourceURL,
      let bundled = Bundle(url: resources.appendingPathComponent("BrokBot_BrokMac.bundle"))
    {
      return bundled
    }
    return .module
  }
}
