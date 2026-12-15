import Foundation
import GRDB
import BrahmaSafety
import BrahmaFoundation

/// How the queue lands a candidate on `main` (Plan 4a): both rebase the item's commits onto `main` first.
public enum MergeStrategy: String, Codable, CaseIterable, Sendable, DatabaseValueConvertible {
    case ff, merge

    public var title: String {
        switch self {
        case .ff: "Rebase + fast-forward"
        case .merge: "Rebase + merge commit"
        }
    }
}
