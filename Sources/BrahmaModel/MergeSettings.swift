import Foundation
import BrahmaSafety
import BrahmaFoundation

/// A company's merge settings, as the queue reads them.
public struct MergeSettings: Equatable, Sendable {
    /// The check run on every candidate besides the item's own pinned check; nil: none.
    public var mainCheck: CheckSpec?
    public var batchSize: Int
    public var strategy: MergeStrategy
    public static let batchRange = 1...8
    public static let defaultBatchSize = 1
    /// PR mode (Plan X8) takes one request per batch whatever `batchSize` says: each item is its own pull request.
    public static let prBatchSize = 1

    public init(mainCheck: CheckSpec? = nil, batchSize: Int = MergeSettings.defaultBatchSize, strategy: MergeStrategy = .ff) {
        self.mainCheck = mainCheck; self.batchSize = batchSize; self.strategy = strategy
    }
}
