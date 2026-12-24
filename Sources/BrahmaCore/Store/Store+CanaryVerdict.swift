import Foundation
import GRDB

/// A failed sandbox canary run whose key has not passed since (SVC-9 fix-check N4). It stands, whatever other keys pass and
/// whether or not its alert was acknowledged, until that key passes, or until the engine no longer asks for the key and every key
/// it does ask for has a pass. The order is the order of the writes: no two times are compared.
struct CanaryFailure: Codable, Equatable {
    var fingerprint: String, shape: String, osVersion: String, macOSBuild: String
    /// When the run ended, and what it found (redacted): only shown.
    var at: Date
    var detail: String
    /// The engine asks for this key no longer (its last waiting agent left, another CLI build, macOS or probe set), or its run
    /// showed that it will not as it is: no run may ever end the failure, so any other pass does.
    var unasked = false
    /// Another key has passed since.
    var passedSince = false

    init(_ key: SandboxCanaryKey, at: Date, detail: String, unasked: Bool) {
        fingerprint = key.fingerprint; shape = key.shape; osVersion = key.osVersion; macOSBuild = key.macOSBuild
        self.at = at; self.detail = detail; self.unasked = unasked
    }

    var key: SandboxCanaryKey { .init(fingerprint: fingerprint, shape: shape, osVersion: osVersion, macOSBuild: macOSBuild) }
}

extension Store {
    /// The `measureMeta` row with the failures that stand (JSON).
    static let canaryFailuresKey = "canaryFailures"

    /// The failures that stand; nil in a store written before they were kept (or when the row does not read), where only the
    /// alert says what failed (`lastCanaryVerdict`).
    static func canaryFailures(_ db: Database) throws -> [CanaryFailure]? {
        guard let text = try String.fetchOne(db, sql: "SELECT value FROM measureMeta WHERE key = ?", arguments: [canaryFailuresKey]) else { return nil }
        do { return try JSONDecoder().decode([CanaryFailure].self, from: Data(text.utf8)) } catch { return nil }
    }

    private static func setCanaryFailures(_ db: Database, _ failures: [CanaryFailure]) throws {
        let text = String(decoding: try JSONEncoder().encode(failures), as: UTF8.self)
        try db.execute(sql: "INSERT OR REPLACE INTO measureMeta (key, value) VALUES (?, ?)", arguments: [canaryFailuresKey, text])
    }

    /// A failed run of `key`. `unasked`: the run already showed that the key will not be asked for as it is. `revoking`: the
    /// keys whose earlier pass goes with it, in the same write, because a probe reached what it must not (`CanaryRun.reached`):
    /// from then on no sandboxed turn of such a key starts until it passes again. A run that proves nothing revokes nothing, so
    /// a bad connection does not stop every company.
    package func recordCanaryFailure(_ key: SandboxCanaryKey, detail: String, unasked: Bool = false, revoking: [SandboxCanaryKey] = [],
                                     now: Date = Store.now()) throws {
        let shown: String
        // Redacted whole, then cut: what a cut leaves of a value no gate finds.
        do { shown = Store.flat(try redact(detail), max: 400) } catch { shown = "its detail cannot be shown until the secrets are loaded" }
        try writer.write { db in
            let others = (try Self.canaryFailures(db) ?? []).filter { $0.key != key }
            try Self.setCanaryFailures(db, others + [CanaryFailure(key, at: now, detail: shown, unasked: unasked)])
            for gone in revoking {
                try db.execute(sql: "DELETE FROM sandboxCanary WHERE cliFingerprint = ? AND settingsShape = ? AND osVersion = ? AND macOSBuild = ?",
                               arguments: [gone.fingerprint, gone.shape, gone.osVersion, gone.macOSBuild])
            }
        }
    }

    /// What `brahma canary run` found, recorded as the engine records its own runs: a pass for the key the run verified (with
    /// `version`, the CLI's), which is returned; else the failure, against the key it tried, whose earlier pass goes when a
    /// probe got through. A run that got as far as no key has nothing to be kept against. M2: the command cannot see which keys
    /// the engine is still failing, so it never answers the sandbox-check alert itself; the engine does.
    package func recordOwnerCanary(_ run: CanaryRun, version: String?, now: Date = Store.now()) throws -> SandboxCanaryKey? {
        if var key = run.verified, run.passes(key), let cliKey = run.cliKey {
            key.cliVersion = version
            try recordCanary(key, cliKey: cliKey, detail: run.detail, now: now, resolveAlert: false)
            return key
        }
        if let key = run.tried {
            try recordCanaryFailure(key, detail: run.detail, revoking: run.reached ? [key] : [], now: now)
        }
        return nil
    }

    /// `key` passed, in the caller's transaction. A store that kept no failures yet starts to with a pass that answers the alert
    /// (`resolveAlert`); until then the alert goes on deciding.
    static func canaryPassed(_ db: Database, key: SandboxCanaryKey, resolveAlert: Bool) throws {
        guard var failures = try canaryFailures(db) ?? (resolveAlert ? [] : nil) else { return }
        failures.removeAll { $0.key == key }
        for i in failures.indices { failures[i].passedSince = true }
        try setCanaryFailures(db, failures)
    }

    /// The engine's look at the failures that stand: one of a key it asks for no longer (`unasked`) ends once every key asked for
    /// now has a pass (`allVerified`), and one whose key has a pass (recorded while the failing run was going) ends as the gate
    /// takes that pass. Keys are their `text`; `asked`: those the engine or an agent asks for now; `failing`: those this engine
    /// waits to try again. With no failure left the open sandbox-check alert is answered. `look`: the engine just found out all it
    /// asks for, so a pass from before the failure is enough (nothing else would end it: a verified key is not run again);
    /// between two looks another check must have passed since. In a store written before the failures were kept, which cannot say
    /// what failed, a look answers an alert older than the newest pass, and the record starts.
    func settleCanaryFailures(asked: Set<String>, failing: Set<String>, allVerified: Bool, look: Bool, now: Date,
                              unasked: (SandboxCanaryKey) -> Bool) throws {
        try writer.write { db in
            guard let before = try Self.canaryFailures(db) else {
                guard look, allVerified, failing.isEmpty, let alert = try Self.newestSandboxCheckAlert(db), alert.open,
                      let passed = try Date.fetchOne(db, sql: "SELECT MAX(passedAt) FROM sandboxCanary"), passed > alert.raised else { return }
                try Self.setCanaryFailures(db, [])
                try resolveEngineAlerts(db, reasons: [EngineAlerts.sandboxCheckReason], now: now)
                return
            }
            var failures: [CanaryFailure] = []
            for var failure in before {
                let key = failure.key, isAsked = asked.contains(key.text)
                if !isAsked, unasked(key) { failure.unasked = true }
                if !isAsked, failure.unasked, allVerified, look || failure.passedSince { continue }
                if !failing.contains(key.text), try Self.sandboxVerified(db, key) { continue }
                failures.append(failure)
            }
            if failures != before { try Self.setCanaryFailures(db, failures) }
            if failing.isEmpty, failures.isEmpty { try resolveEngineAlerts(db, reasons: [EngineAlerts.sandboxCheckReason], now: now) }
        }
    }

    /// When the newest sandbox-check alert was raised, and whether any is still open.
    private static func newestSandboxCheckAlert(_ db: Database) throws -> (raised: Date, open: Bool)? {
        let alerts = Ask.filter(Column("kind") == AskKind.engineAlert
                                && Column("subjectId") == EngineAlerts.askSubject(reason: EngineAlerts.sandboxCheckReason))
        guard let newest = try alerts.order(Column("createdAt").desc).fetchOne(db) else { return nil }
        return (newest.createdAt, try alerts.filter(Column("status") == AskStatus.pendingOwner.rawValue).fetchCount(db) > 0)
    }

    /// The sandbox canary's last verdict as the Store remembers it, which is also what the running engine shows: failed while any
    /// failure stands, else the newest recorded pass; nil when there is neither. A store written before the failures were kept
    /// knows only the alert: failed while it is open, or unless a pass is newer than it.
    func lastCanaryVerdict() throws -> EngineGauges.Canary? {
        try writer.read { db in
            let pass = try Row.fetchOne(db, sql: "SELECT cliVersion, passedAt FROM sandboxCanary ORDER BY passedAt DESC, rowid DESC LIMIT 1")
            let passed: Date? = pass?["passedAt"]
            if let failures = try Self.canaryFailures(db) {
                if let last = failures.max(by: { $0.at < $1.at }) { return .init(passed: false, detail: last.detail, at: last.at) }
            } else if let alert = try Self.newestSandboxCheckAlert(db) {
                if alert.open { return .init(passed: false, detail: "its alert is still open", at: alert.raised) }
                if alert.raised >= (passed ?? .distantPast) { return .init(passed: false, detail: "no check passed since", at: alert.raised) }
            }
            return pass.map { .init(passed: true, detail: "claude \($0["cliVersion"] as String? ?? "?")", at: passed) }
        }
    }
}
