import Foundation
import BrahmaCore

/// Work › Merge queue (Plan 4a Task 8b). The owner's writes go through the owner-only Store methods; nothing here moves `main`
/// or sets a request's status (the engine is the referee).
extension AppModel {
    /// The merge queue's raw rows (Plan G6: internal; `mergeRows` is what is drawn).
    var mergeRequestRows: [MergeRow] {
        var keys: [String: String] = [:], titles: [String: String] = [:], holders: [String: String] = [:]
        for item in snapshot.work.items {
            keys[item.id] = item.key
            titles[item.id] = item.title
            if let holder = item.ownerId { holders[item.id] = holder }
        }
        return MergeRows.make(snapshot.merge, itemKeys: keys, itemTitles: titles, holders: holders, handles: handles, timeZone: ownerTimeZone)
    }

    var mergeQueueHeader: MergeHeader { MergeHeader.make(snapshot.merge) }

    /// Plan G6 (D1): the merge queue as drawn, memoized by the gate's token and the rows.
    public var mergeRows: [ShownMergeRow] {
        let gate = displayGate(for: selectedCompanyId)
        let rows = mergeRequestRows
        let tz = ownerTimeZone
        let key = rows.map { [$0.id, $0.ref, $0.itemKey, $0.title, $0.holder, $0.detail, $0.commit, $0.when, $0.status.rawValue,
                              "\($0.position ?? -1)", "\($0.canRetry)"].joined(separator: "\u{1}") }.joined(separator: "\u{0}")
        return mergeMemo.value(fingerprint: gate.fingerprint, raw: key) {
            let cache = LineCache(gate: gate)
            return rows.map { ShownRows.merge($0, gate: gate, timeZone: tz, lines: cache) }
        }
    }

    /// Plan G6 (D1): the queue's header strip as drawn.
    public var mergeHeader: ShownMergeHeader {
        ShownRows.mergeHeader(mergeQueueHeader, openCount: snapshot.merge.open.count, gate: displayGate(for: selectedCompanyId))
    }

    /// Open requests (the sidebar chip).
    public var openMergeCount: Int { snapshot.merge.open.count }

    /// A fresh form over the stored settings, raw (tests).
    var mergeSettingsForm: MergeSettingsForm { MergeSettingsForm(snapshot.merge.settings) }
    /// Ruling G-R15: the sheet's form, through the company's gate (redacted or locked where the stored settings hold a value).
    public var gatedMergeSettingsForm: MergeSettingsForm { MergeSettingsForm(snapshot.merge.settings, gate: companyGate) }

    /// True when the settings were saved; false (with `errorMessage` set) when the form or the write was refused, so the sheet
    /// can stay open with what was typed.
    @discardableResult
    public func saveMergeSettings(_ form: MergeSettingsForm) async -> Bool {
        guard let companyId = selectedCompanyId else { return false }
        // Ruling G-R15: a locked field is kept as stored; a placeholder left in a field the save writes is refused, here.
        let write: MergeSettingsForm
        do { write = try form.writable(stored: MergeSettingsForm(try store.mergeSettings(companyId: companyId))) } catch {
            errorMessage = (error as? WorkError)?.message ?? "\(error)"
            return false
        }
        if let message = write.validate() { errorMessage = message; return false }
        let settings = write.settings
        return await ownerWrite("save the merge settings") { store in try store.setMergeSettings(companyId: companyId, settings, by: .owner) } != nil
    }

    /// Owner only: a `failed` request goes back in the queue as a fresh one (`Store.requestMergeRetry`).
    public func retryMerge(requestId: String) async {
        await ownerWrite("retry the merge") { store in try store.requestMergeRetry(requestId: requestId, by: .owner) }
    }

    /// Owner only: releases the hold (`Store.resumeMergeQueue`; a root-behind hold is released only once the root is on `main`).
    public func resumeMergeQueue() async {
        guard let companyId = selectedCompanyId else { return }
        await ownerWrite("resume the merge queue") { store in try store.resumeMergeQueue(companyId: companyId, by: .owner) }
    }

    /// The item inspector's MERGE section (Task 10): branch against `main`, verified commit, latest request and its tail, loaded
    /// detached (store and git).
    public func itemMergeDetail(itemKey: String) async -> ItemMergeDetail? {
        guard let item = item(key: itemKey) else { return nil }
        let store = self.store, workspace = work.workspace
        do {
            return try await Task.detached { try ItemMergeDetail.load(store: store, item: item, workspace: workspace) }.value
        } catch {
            report(error)
            return nil
        }
    }

    /// The item's open (or just-finished) request and its queue position as an agent's orientation shows it, loaded detached.
    public func itemMerge(itemKey: String) async -> MergeOrientation? {
        guard let companyId = selectedCompanyId else { return nil }
        let store = self.store
        do {
            return try await Task.detached {
                guard let item = try store.workItems(companyId: companyId).first(where: { $0.key.caseInsensitiveCompare(itemKey) == .orderedSame })
                else { return nil }
                return try MergeOrientation.load(store: store, item: item)
            }.value
        } catch {
            report(error)
            return nil
        }
    }
}
