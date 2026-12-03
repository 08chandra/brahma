import Foundation
import GRDB

/// What the remote `main` fetch (Plan X8 Task 6, spec §8.5.3, owner decision 18) records: the company's import mark when an
/// untrusted commit arrives or the remote `main` was rewritten, the owner alerts it raises once, and the commits this company's
/// engine pushed and saw merged (trust route (c)).
extension Store {
    /// The mark an untrusted commit on the remote `main` puts on the company (the import mark `trust-import` ends).
    static let remoteMainImportSource = "import: github"
    static let rewrittenMarker = " (main rewritten at "
    static let rewrittenFromMarker = " from "

    /// The mark a rewritten remote `main` puts on the company: it names the fetched tip `trust-import` resets local `main` to,
    /// and (Ruling X8-42) the local `main` the hold was taken against — the reset happens only from exactly that head.
    static func remoteMainRewrittenSource(_ tip: String, from head: String) -> String {
        remoteMainImportSource + rewrittenMarker + tip + rewrittenFromMarker + head + ")"
    }

    /// What a rewritten-main mark names — the tip and the local head it was taken against — or nil for any other mark (a plain
    /// `import: github`, or a mark without the head: treated as plain, nothing is reset).
    static func rewrittenMark(inMark source: String) -> (tip: String, from: String)? {
        let prefix = remoteMainImportSource + rewrittenMarker
        guard source.hasPrefix(prefix), source.hasSuffix(")") else { return nil }
        let parts = source.dropFirst(prefix.count).dropLast().components(separatedBy: rewrittenFromMarker)
        guard parts.count == 2, RemoteCommit.isSHA(parts[0]), RemoteCommit.isSHA(parts[1]) else { return nil }
        return (parts[0], parts[1])
    }

    /// The tip a rewritten-main mark names, or nil for any other mark.
    static func rewrittenTip(inMark source: String) -> String? { rewrittenMark(inMark: source)?.tip }

    /// Marks the company `import: github` (or, rewound, `import: github (main rewritten at <tip> from <head>)`) with
    /// `Store.markImported`, never touching `company.importedFrom`. The plain mark replaces a standing rewritten-main one only
    /// when the caller says the remote `main` again contains the local one (`rewriteOver`: a fetch that was not rewound);
    /// otherwise a standing rewritten mark stays (its tip is what `trust-import` resets to). Returns whether the mark changed.
    /// An activity line says why.
    @discardableResult
    func markRemoteMainImported(companyId: String, rewrittenAt tip: String?, from head: String? = nil, rewriteOver: Bool = false,
                                why: String, now: Date) throws -> Bool {
        let source: String
        if let tip {
            guard let head, RemoteCommit.isSHA(head) else { throw WorkError.invalid("a rewritten-main mark names the local head it was taken against") }
            source = Self.remoteMainRewrittenSource(tip, from: head)
        } else {
            source = Self.remoteMainImportSource
        }
        return try writer.write { db in
            guard let company = try Company.fetchOne(db, key: companyId) else { throw WorkError.notFound("no such company") }
            let standing = try String.fetchOne(db, sql: "SELECT source FROM companyTaint WHERE companyId = ? AND source LIKE 'import: %'",
                                               arguments: [companyId])
            if standing == source { return false }
            if tip == nil, !rewriteOver, let standing, Self.rewrittenMark(inMark: standing) != nil { return false }
            try Self.markImported(db, companyId: companyId, source: source, profile: company.permissionProfile.rawValue, now: now)
            try ActivityEvent(companyId: companyId, agentId: nil, turnId: nil, kind: .error,
                              text: "The company is marked \(source): \(Self.flat(why, max: 300)). Run brahma company trust-import "
                                + "\(Self.flat(company.name, max: 80)) once you have looked at it.", createdAt: now).insert(db)
            return true
        }
    }

    /// The company's standing rewritten-main mark, if any (`rewrittenMark`).
    func rewrittenMainHold(companyId: String) throws -> (tip: String, from: String)? {
        guard let mark = try importTaint(companyId: companyId) else { return nil }
        return Self.rewrittenMark(inMark: mark)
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
