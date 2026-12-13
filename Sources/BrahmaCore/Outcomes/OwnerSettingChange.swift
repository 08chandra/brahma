import Foundation
import GRDB

/// Plan O (owner decision 11, spec §7): one change of an owner setting, written by the owner setter itself in the same
/// transaction, from now on (no backfill). `fromValue` and `toValue` are engine words only (enum raw values, numbers), never
/// company text. Read by the Results timeline's turning points.
public struct OwnerSettingChange: Codable, Equatable, Sendable, FetchableRecord, MutablePersistableRecord {
    public static let databaseTableName = "ownerSettingChange"

    /// The settings that are logged. Closed: a new kind is a spec change.
    public enum SettingKind: String, Codable, CaseIterable, Sendable, DatabaseValueConvertible {
        case autonomy, usageMode, autoMerge, autoMergeSmall, ultraShare, stop, resume
    }

    public var id: Int64?
    /// Nil for an owner-wide setting (the owner-wide auto-merge, the stop and the resume).
    public var companyId: String?
    public var kind: SettingKind
    public var fromValue: String?
    public var toValue: String?
    public var createdAt: Date

    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

extension Store {
    /// Records one setting change inside the setter's own transaction. A change to the same value records nothing.
    /// Internal: only the owner setters call it.
    static func recordSettingChange(db: Database, companyId: String?, kind: OwnerSettingChange.SettingKind, from: String?,
                                    to: String?, now: Date) throws {
        guard from != to else { return }
        var row = OwnerSettingChange(companyId: companyId, kind: kind, fromValue: from, toValue: to, createdAt: now)
        try row.insert(db)
    }

    /// The logged changes for one company (and the owner-wide ones, `companyId` nil rows) since `since`, oldest first. With
    /// `companyId` nil, every row.
    public func settingChanges(companyId: String?, since: Date) throws -> [OwnerSettingChange] {
        try writer.read { db in
            var request = OwnerSettingChange.filter(Column("createdAt") >= since)
            if let companyId { request = request.filter(Column("companyId") == companyId || Column("companyId") == nil) }
            return try request.order(Column("createdAt"), Column("id")).fetchAll(db)
        }
    }
}
