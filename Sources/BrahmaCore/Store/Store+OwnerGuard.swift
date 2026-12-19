import Foundation
import GRDB

/// One `sandboxCanary` row: the sandbox canary passed for this CLI build and probe set, settings shape, macOS version and macOS
/// build (`v5-owner-guard`; the build since Plan S Task S7c, `vS-canary-auto`, addendum §5).
public struct SandboxCanaryKey: Hashable, Sendable {
    public var fingerprint: String
    public var shape: String
    public var osVersion: String
    /// `kern.osversion` (`MacOSBuild.current()`, `SandboxCanaryGate.macOSBuild`): a macOS update keeping the marketing version
    /// still needs a new pass.
    public var macOSBuild: String
    /// The CLI's `--version`, for the log and the alert (not part of the key).
    public var cliVersion: String?

    public init(fingerprint: String, shape: String, osVersion: String, macOSBuild: String, cliVersion: String? = nil) {
        self.fingerprint = fingerprint; self.shape = shape; self.osVersion = osVersion; self.macOSBuild = macOSBuild
        self.cliVersion = cliVersion
    }

    public static func == (a: Self, b: Self) -> Bool {
        a.fingerprint == b.fingerprint && a.shape == b.shape && a.osVersion == b.osVersion && a.macOSBuild == b.macOSBuild
    }
    public func hash(into h: inout Hasher) { h.combine(fingerprint); h.combine(shape); h.combine(osVersion); h.combine(macOSBuild) }
    var text: String { "\(fingerprint)|\(shape)|\(osVersion)|\(macOSBuild)" }
}

extension Store {
    /// The process of a turn, recorded right after it was spawned (`StreamEvent.spawned`).
    public func setTurnPid(turnId: String, pid: Int32) throws {
        try writer.write { db in _ = try Turn.filter(key: turnId).updateAll(db, Column("pid").set(to: pid)) }
    }

    /// The processes of the turns still in progress, as the database recorded them (informational: no start-time check, so a
    /// crash's leftover row could name a reused pid). The owner-command guard and every stop path use `recordedTurnLeaders`
    /// instead; nothing signals from this set.
    public func runningTurnPids() throws -> Set<Int32> {
        try writer.read { db in try Self.runningTurnPids(db) }
    }

    static func runningTurnPids(_ db: Database) throws -> Set<Int32> {
        Set(try Int32.fetchAll(db, sql: "SELECT pid FROM turn WHERE outcome = ? AND pid IS NOT NULL",
                               arguments: [TurnOutcome.inProgress.rawValue]))
    }


    /// The live leaders of the turns the runner recorded under `<runDir>/turns` (`TurnRecords`), read without changing
    /// anything (a damaged record is skipped, never quarantined): what an owner command run from a shell checks its ancestry
    /// against. The runner records the leader at spawn, the same pid `StreamEvent.spawned` reports and `turn.pid` stores; the
    /// database is not opened, so a read-only command (`brahma restore --dry-run`) touches no file of it. A pid whose start
    /// time no longer matches the record is a reused pid and does not count.
    public static func recordedTurnLeaders(paths: BrahmaPaths) -> Set<Int32> {
        let dir = paths.runDir.appending(path: "turns", directoryHint: .isDirectory)
        var out = Set<Int32>()
        for agentId in TurnRecords.agentIds(in: dir) {
            guard let url = try? TurnRecords.file(agentId: agentId, in: dir) else { continue }
            var st = stat()
            guard lstat(url.path, &st) == 0, st.st_mode & S_IFMT == S_IFREG, let data = FileManager.default.contents(atPath: url.path),
                  let records = try? JSONDecoder().decode([TurnRecord].self, from: data) else { continue }
            for r in records where r.leader > 0 {
                if let entry = ProcessTable.entry(r.leader), entry.start == r.leaderStart { out.insert(r.leader) }
            }
        }
        return out
    }

    /// Whether the sandbox canary passed for this key.
    public func sandboxVerified(fingerprint: String, shape: String, osVersion: String, macOSBuild: String) throws -> Bool {
        try writer.read { db in
            try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM sandboxCanary WHERE cliFingerprint = ? AND settingsShape = ? AND osVersion = ? AND macOSBuild = ?
                """, arguments: [fingerprint, shape, osVersion, macOSBuild]) ?? 0 > 0
        }
    }

    public func sandboxVerified(_ key: SandboxCanaryKey) throws -> Bool {
        try sandboxVerified(fingerprint: key.fingerprint, shape: key.shape, osVersion: key.osVersion, macOSBuild: key.macOSBuild)
    }

    /// Records a passing canary (replacing an earlier pass of the same key) and, with `resolveAlert`, answers the open
    /// sandbox-check alert (the gate passes false while another key is still failing). `cliKey`: the CLI build alone
    /// (`CLIFingerprint.key`), what "tested" means for the hold on claude updates (S7c).
    /// On a Mac a key without a readable macOS build (`MacOSBuild.unknown`, or empty) is refused, never stored (S7c fix round 1,
    /// M3): such a pass would verify every Mac whose build read failed.
    public func recordCanary(_ key: SandboxCanaryKey, cliKey: String, detail: String, now: Date = Store.now(), resolveAlert: Bool = true) throws {
        try MacOSBuild.requireKnown(key.macOSBuild)
        try writer.write { db in
            try db.execute(sql: """
                INSERT OR REPLACE INTO sandboxCanary (cliFingerprint, settingsShape, osVersion, macOSBuild, cliKey, cliVersion, passedAt, detail)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [key.fingerprint, key.shape, key.osVersion, key.macOSBuild, cliKey, key.cliVersion, now, detail])
            if resolveAlert { try resolveEngineAlerts(db, reasons: [EngineAlerts.sandboxCheckReason], now: now) }
        }
    }

    /// The tested claude build (S7c, addendum §7): the CLI key and version of the newest `sandboxCanary` row; nil when no canary
    /// ever passed (or the read failed: nothing is shown as tested).
    public func testedClaude() -> (cliKey: String, cliVersion: String?)? {
        do {
            let row = try writer.read { db in
                try Row.fetchOne(db, sql: "SELECT cliKey, cliVersion FROM sandboxCanary ORDER BY passedAt DESC, rowid DESC LIMIT 1")
            }
            guard let row else { return nil }
            return (cliKey: row["cliKey"], cliVersion: row["cliVersion"])
        } catch {
            return nil
        }
    }

    /// The sandbox canary's last verdict as the Store remembers it (the service's status before this engine ran one): failed
    /// while the sandbox-check alert is open, else the newest recorded pass; nil when there is neither.
    func lastCanaryVerdict() throws -> EngineGauges.Canary? {
        try writer.read { db in
            let open = try Ask.filter(Column("kind") == AskKind.engineAlert && Column("status") == AskStatus.pendingOwner.rawValue
                                      && Column("subjectId") == EngineAlerts.askSubject(reason: EngineAlerts.sandboxCheckReason)).fetchCount(db)
            if open > 0 { return .init(passed: false, detail: "its alert is still open") }
            guard let row = try Row.fetchOne(db, sql: "SELECT cliVersion FROM sandboxCanary ORDER BY passedAt DESC, rowid DESC LIMIT 1") else {
                return nil
            }
            return .init(passed: true, detail: "claude \(row["cliVersion"] as String? ?? "?")")
        }
    }

    /// Whether this CLI build has any canary pass (any shape, any key): with the hold on, no turn of any profile runs on a
    /// build without one (`Orchestrator.requireBuildTested`). A failed read is untested (fail closed: the turn waits).
    public func claudeBuildTested(cliKey: String) -> Bool {
        do {
            return try writer.read { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sandboxCanary WHERE cliKey = ?", arguments: [cliKey]) ?? 0 > 0
            }
        } catch {
            return false
        }
    }

    /// The owner's hold on claude updates (`ownerPrefs.holdClaudeUpdates`, default off: no row is off). A failed read throws
    /// (S7c fix round 1, M2): it is never "off". The launch path and the concierge refuse the turn on it; a `claude` started
    /// outside a turn takes `holdClaudeUpdatesForSpawn()`; only a display may show it as off.
    public func holdClaudeUpdates() throws -> Bool {
        let value = try writer.read { db in try Bool.fetchOne(db, sql: "SELECT holdClaudeUpdates FROM ownerPrefs WHERE id = 1") }
        return value == true
    }

    /// The hold for a `claude` the engine, the CLI or the app starts outside a turn's launch (the doctor and its exec, the
    /// periodic `--version`, the canary, probes, extension checks): a failed read holds (`DISABLE_AUTOUPDATER=1`, the CLI does
    /// not update itself), never lets the CLI update (S7c fix round 1, M2).
    public func holdClaudeUpdatesForSpawn() -> Bool {
        let held: Bool
        do { held = try holdClaudeUpdates() } catch { held = true }
        return held
    }

    /// Sets the hold (the owner shell and the app; the engine reads it on its next turn).
    public func setHoldClaudeUpdates(_ on: Bool) throws {
        try writer.write { db in
            try db.execute(sql: """
                INSERT INTO ownerPrefs (id, holdClaudeUpdates) VALUES (1, ?)
                ON CONFLICT(id) DO UPDATE SET holdClaudeUpdates = excluded.holdClaudeUpdates
                """, arguments: [on])
        }
    }

    /// Answers the open sandbox-check alert (a waiting key passed outside the engine and no other waited-on key is failing).
    public func resolveSandboxCheckAlert(now: Date = Store.now()) throws {
        try writer.write { db in try resolveEngineAlerts(db, reasons: [EngineAlerts.sandboxCheckReason], now: now) }
    }

    /// Gives back one use of each grant (I2): a turn that consumed them and then did not launch. A grant revoked since stays
    /// revoked; only its counts go back.
    func restoreGrants(ids: [String], now: Date = Store.now()) throws {
        guard !ids.isEmpty else { return }
        try writer.write { db in
            for id in ids {
                guard var g = try Grant.fetchOne(db, key: id), g.useCount > 0 else { continue }
                g.useCount -= 1
                if let uses = g.usesLeft { g.usesLeft = uses + 1 }
                try g.update(db)
            }
        }
    }
}
