import Foundation
import WebKit
import BrahmaCore

/// Where the app's WebKit content rule lists are compiled (fix-check after the SVC-9 review): a store under the data home's
/// cache (`<home>/cache/webkit-rule-lists`, 0700), never the default store, which writes
/// `~/Library/WebKit/<bundle id>/ContentRuleLists` (one folder per harness copy's throwaway identifier). Set at boot
/// (`AppDelegate.prepare`); before that, nothing compiles and the caller shows its error state.
@MainActor enum RuleListStore {
    static var directory: URL?

    /// The data home's store, its folder made on first use.
    static func store() throws -> WKContentRuleListStore {
        guard let directory else { throw WorkError.invalid("no content rule list store (the data home is not set up yet)") }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let store = WKContentRuleListStore(url: directory) else { throw WorkError.invalid("no content rule list store") }
        return store
    }

    static func directory(for paths: BrahmaPaths) -> URL { paths.cacheDir.appending(path: "webkit-rule-lists", directoryHint: .isDirectory) }
}
