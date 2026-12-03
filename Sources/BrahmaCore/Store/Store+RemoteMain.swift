import Foundation
import GRDB

/// What the remote `main` fetch (Plan X8 Task 6, spec §8.5.3, owner decision 18) records: the company's import mark when an
/// untrusted commit arrives or the remote `main` was rewritten, the owner alerts it raises once, and the commits this company's
/// engine pushed and saw merged (trust route (c)).
extension Store {
    /// The mark an untrusted commit on the remote `main` puts on the company (the import mark `trust-import` ends).
    static let remoteMainImportSource = "import: github"
    static let rewrittenMarker = " (main rewritten at "

    /// The mark a rewritten remote `main` puts on the company: it names the fetched tip `trust-import` resets local `main` to.
    static func remoteMainRewrittenSource(_ tip: String) -> String { remoteMainImportSource + rewrittenMarker + tip + ")" }

    /// The tip a rewritten-main mark names, or nil for any other mark.
    static func rewrittenTip(inMark source: String) -> String? {
        guard source.hasPrefix(remoteMainImportSource + rewrittenMarker), source.hasSuffix(")") else { return nil }
        let sha = String(source.dropFirst((remoteMainImportSource + rewrittenMarker).count).dropLast())
        return RemoteCommit.isSHA(sha) ? sha : nil
    }

    /// Marks the company `import: github` (or, rewound, `import: github (main rewritten at <tip>)`) with `Store.markImported`,
    /// never touching `company.importedFrom`. A standing rewritten-main mark is never replaced by the plain one (its tip is what
    /// `trust-import` resets to). Returns whether the mark changed. An activity line says why.
    @discardableResult
    func markRemoteMainImported(companyId: String, rewrittenAt tip: String?, why: String, now: Date) throws -> Bool {
        let source = tip.map(Self.remoteMainRewrittenSource) ?? Self.remoteMainImportSource
        return try writer.write { db in
            guard let company = try Company.fetchOne(db, key: companyId) else { throw WorkError.notFound("no such company") }
            let standing = try String.fetchOne(db, sql: "SELECT source FROM companyTaint WHERE companyId = ? AND source LIKE 'import: %'",
                                               arguments: [companyId])
            if standing == source { return false }
            if tip == nil, let standing, Self.rewrittenTip(inMark: standing) != nil { return false }
            try Self.markImported(db, companyId: companyId, source: source, profile: company.permissionProfile.rawValue, now: now)
            try ActivityEvent(companyId: companyId, agentId: nil, turnId: nil, kind: .error,
                              text: "The company is marked \(source): \(Self.flat(why, max: 300)). Run brahma company trust-import "
                                + "\(Self.flat(company.name, max: 80)) once you have looked at it.", createdAt: now).insert(db)
            return true
        }
    }

    /// One engine alert per `reason`, ever (a later raise for the same reason changes nothing). Returns whether it was raised.
    @discardableResult
    func alertOwnerOnce(companyId: String, reason: String, text: String, now: Date) throws -> Bool {
        try writer.write { db in
            let filed = try Ask.filter(Column("companyId") == companyId && Column("kind") == AskKind.engineAlert
                                       && Column("subjectId") == Store.engineAlertKey(reason)).fetchCount(db)
            guard filed == 0 else { return false }
            try EngineAlerts.raise(store: self, db: db, text: text, now: now, reason: reason, companyId: companyId)
            return true
        }
    }

    /// The commits this company's engine pushed whose PRs GitHub reported merged (`prLanding.pushedSHA` of its `merged`
    /// landings): trust route (c). Only this company's.
    func engineLandedSHAs(companyId: String) throws -> Set<String> {
        try writer.read { db in
            Set(try String.fetchAll(db, sql: "SELECT pushedSHA FROM prLanding WHERE companyId = ? AND state = ?",
                                    arguments: [companyId, PRLandingState.merged.rawValue]))
        }
    }
}
