import BrokCore
import Foundation

/// Re-exports BrokCore's GitHub Releases update parser and models to BrokMac without requiring a
/// direct BrokCore dependency in BrokMac.
public typealias BrokSemanticVersion = BrokCore.SemanticVersion
public typealias BrokGitHubRelease = BrokCore.BrokReleaseInfo
public typealias BrokUpdateFeedParser = BrokCore.UpdateFeedParser
