import Foundation
import GRDB

/// The engine's record of where `refs/heads/main` stands. `company.mainCommit` advances only from the engine: the repository
/// import at creation, its merges of verified and reviewed items, and content the owner accepted (`acceptMainCommit`: the
/// current head, or a quarantine of the root checkout). A dirty root checkout is never committed (the merge queue
/// quarantines it). An agent that moves `main` by any other route (a reset, a rewrite, or a fast-forward of unreviewed
/// commits) makes the head differ from the record; claims and merges are then refused and the owner is alerted until the
/// owner accepts it. Nothing resolves that alert by itself.
///
/// Before the engine moves `main` it writes the head it is moving to as `company.pendingMainCommit`, and records it as
/// `mainCommit` after. A crash in between leaves `main` at the pending head, which the guard accepts and records.
extension Store {
    static func mainAlertReason(_ companyId: String) -> String { "main:\(companyId)" }

    /// Engine use only: records the head the engine itself produced.
    func recordMainCommit(companyId: String, commit: String) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE company SET mainCommit = ? WHERE id = ?", arguments: [commit, companyId])
        }
    }

    /// Makes the workspace a repository and checks `main` against the record (`checkMain`).
    func prepareRepo(company: Company) throws {
        let git = gitWorkspace(root: URL(fileURLWithPath: company.workspacePath, isDirectory: true), companyId: company.id)
        try git.ensureRepo()
        try checkMain(company: company, git: git)
    }

    /// Passes only when `refs/heads/main` is exactly the recorded head, or exactly the pending head the engine was moving it
    /// to (that one is then recorded). A different head (descendant or not), an unreadable one, or no record at all raises
    /// one owner alert and throws `mainChangedMessage`. The alert is never resolved here. Merges call this too and hold while
    /// it throws.
    func checkMain(company: Company, git: GitWorkspace? = nil) throws {
        let git = git ?? gitWorkspace(root: URL(fileURLWithPath: company.workspacePath, isDirectory: true), companyId: company.id)
        var current: String?
        do { current = try git.head(of: GitWorkspace.mainRef) } catch let e as GitError where e.isRepositoryRefusal {
            throw e      // its own alert; main is not known to have moved
        } catch { current = nil }
        // A `main` that is a symbolic ref is not the branch the engine recorded, whatever it points at: fail closed.
        if current != nil, (try? git.mainIsSymbolic()) != false { current = nil }
        let row = try writer.read { try Row.fetchOne($0, sql: "SELECT mainCommit, pendingMainCommit FROM company WHERE id = ?", arguments: [company.id]) }
        let recorded: String? = row?["mainCommit"]
        let pending: String? = row?["pendingMainCommit"]
        if let recorded, let current, recorded == current { return }
        if let pending, let current, pending == current {
            try writer.write { db in
                try db.execute(sql: "UPDATE company SET mainCommit = ?, pendingMainCommit = NULL WHERE id = ? AND pendingMainCommit = ?",
                               arguments: [pending, company.id, pending])
            }
            return
        }
        let reason = Self.mainAlertReason(company.id)
        let open = try writer.read { db in
            try Ask.filter(Column("kind") == AskKind.engineAlert && Column("status") == AskStatus.pendingOwner.rawValue
                           && Column("subjectId") == Store.engineAlertKey(reason)
                           && Column("companyId") == company.id).fetchCount(db)
        }
        if open == 0 {
            try EngineAlerts.raise(store: self, text: "The main branch of \(company.name) changed outside Brahma (it was moved, rewritten or reset). "
                + "Brahma starts no new work and merges nothing there until you have reviewed main and accepted it.", now: Store.now(), reason: reason,
                scope: .company(company.id))
        }
        throw WorkError.conflict(Self.mainChangedMessage)
    }

    // MARK: Adoption (Plan 4a Task 3)

    /// The record takes `main`'s head (`brahma merge adopt-main`; the engine's restore step re-affirms a head it recorded).
    /// Owner and engine only (`.agent` is refused); never while a merge batch is open (its journal owns `main`); never a `main`
    /// that is a symbolic ref or names no commit (B6). The engine (`.system`) only re-affirms: the live head must be the record
    /// and `commit` nil or that head, else `conflict`; it never moves `main` (that is the guard's, with a saved foreign ref).
    /// For the owner, with `commit`
    /// (a commit id or any revision the owner names, a `refs/brahma/foreign/...` tip the guard saved, say) that is not `main`'s
    /// head, `main` is first moved there by compare-and-swap with the root checkout following (refused while the root has
    /// uncommitted edits). Writes activity `main adopted at <sha7> by the owner|the engine`, closes 3a's "main changed
    /// outside Brahma" alert, and returns the recorded commit. The recorded head and `main` as it stands may hold commits that the
    /// new `main` does not: each such head is kept under a ref of its own before anything moves (`GitWorkspace.keepLeaving`; no ref,
    /// no adopt), and an alert that names the ref is written with the record. `told` gets the same words, for the command's
    /// output. Runs git: call it off the actor.
    /// FW-B1 re-review I-1: the owner's adoption takes the owner principal (never from an agent process); the engine's own
    /// re-affirmation is `adoptMainAsEngine` (internal, the orchestrator's alone).
    @discardableResult
    public func adoptMain(companyId: String, commit: String? = nil, expecting: String? = nil, now: Date = Store.now(), owner: OwnerPrincipal,
                          told: (String) -> Void = { _ in }) throws -> String {
        try ProcessRole.refuseInAgentProcess()
        return try adoptMain(companyId: companyId, by: .owner, commit: commit, expecting: expecting, now: now, command: "adopt", told: told)
    }

    /// The engine's re-affirmation of the live head (`by: .system`: never a move; see `adoptMain`). Internal: the orchestrator's
    /// main-guard pass calls it; refused in an agent process.
    @discardableResult
    func adoptMainAsEngine(companyId: String, commit: String? = nil, now: Date = Store.now()) throws -> String {
        try ProcessRole.refuseInAgentProcess()
        return try adoptMain(companyId: companyId, by: .system, commit: commit, now: now, command: "adopt")
    }

    /// `adoptMain`, its refusals worded for the command the owner ran (`adopt` for `brahma merge adopt-main`, `accept` for
    /// `brahma main accept`): the rules are the same, only the verb differs (N5).
    /// `expecting` (Ruling X8-42, fix round 1): the head `main` must still have under the lock for the move to happen — the
    /// check and the swap are one compare-and-set; another head is `conflict`.
    func adoptMain(companyId: String, by sender: Sender, commit: String?, expecting: String? = nil, now: Date, command: String,
                   told: (String) -> Void = { _ in }) throws -> String {
        switch try changeMain(companyId: companyId, by: sender, commit: commit, expecting: expecting, takesOut: false, now: now, command: command, told: told) {
        case .adopted(let head), .nothing(let head), .kept(_, let head): head
        }
    }

    /// The one path of the owner's `adopt-main`, `main accept` and `take-out` (`takesOut`), under main's lock: what is adopted is `main` as it
    /// stands or `commit`, and for a take-out that commit without the engine's folders, made here, so no landing can come in between.
    ///
    /// The owner is told of every head that leaves `main` before it moves, in a transaction of its own: no word, no move. When `main` surely
    /// did not move the words are taken back. After it moved nothing is lost without a word: the root's files may not have followed (the
    /// queue is held then, and the words say it), and a record that the database refuses throws, with where `main` stands and what the guard
    /// makes of it.
    func changeMain(companyId: String, by sender: Sender, commit: String?, expecting: String?, takesOut: Bool, now: Date, command: String,
                    told: (String) -> Void) throws -> MainTakeOut {
        if case .agent = sender { throw WorkError.forbidden("only the owner can adopt main") }
        guard let company = try company(id: companyId) else { throw WorkError.notFound("no such company") }
        let git = gitWorkspace(root: URL(fileURLWithPath: company.workspacePath, isDirectory: true), companyId: company.id)
        let name = Self.flat(company.name, max: 100)
        do {
            return try git.withMainLock { () throws -> MainTakeOut in
                let head = try adoptableMainHead(companyId: companyId, name: name, git: git, command: command)
                if let expecting, head != expecting {
                    throw WorkError.conflict("main of \(name) is at \(head.prefix(12)), not \(expecting.prefix(12)); it moved since")
                }
                var target = head
                let recorded = try self.company(id: companyId)?.mainCommit
                let heads = [recorded, head].compactMap { $0 }
                var words: [(reason: String, text: String)] = [], behind: String?
                if case .system = sender {
                    guard recorded == head, commit == nil || commit == head else {
                        throw WorkError.conflict("main of \(name) is not the recorded head; the engine adopts nothing by itself (the main guard restores it)")
                    }
                } else {
                    if let commit {
                        guard let wanted = try git.revParse(commit) else { throw WorkError.invalid("\(Self.flat(commit, max: 80)) names no commit in the workspace of \(name)") }
                        target = wanted
                    }
                    if takesOut {
                        let base = target
                        guard let made = try git.commitWithoutEngineNames(base) else { return .nothing(head: base) }
                        // The same line pasted again, after work landed on what it made: going back to that commit would take the work out.
                        if base != head, try git.engineNames(trackedBy: head).isEmpty, try git.strictlyIsAncestor(base, of: head) {
                            told("main has \(base.prefix(7)) in it already, without that folder.")
                            return .nothing(head: head)
                        }
                        if company.landing == .pr { return try keepTakeOut(made, of: base, company: company, git: git, now: now, told: told) }
                        target = made
                    } else {
                        // The owner's word never makes the engine's own folder part of `main` (`GitWorkspace.moveMainRef` refuses the
                        // move; this is any commit, the head as it stands by whatever name too). The engine only re-affirms what is recorded.
                        let names = try git.engineNames(trackedBy: target)
                        guard names.isEmpty else {
                            throw WorkError.conflict("could not \(command) main of \(name): \(target.prefix(7)) \(GitWorkspace.engineNamesFault(names)). "
                                + "To have it taken out: \(Self.takeOutCommand(company, target == head ? nil : target))")
                        }
                    }
                    let new = target, stamp = MainGuard.stamp(now)
                    let tell = {
                        let left = try git.keepLeaving(heads, for: new, stamp: stamp)
                        words = left.map { ("main-left:\(companyId)@\($0.ref)", Self.leftMainText($0, now: new, company: company)) }
                        if takesOut, let text = Self.branchesText(company, git: git) { words.append(("main-engine-branches:\(companyId)@\(new)", text)) }
                        // Keyed by the ref, so that one which is still open does not swallow the next.
                        try self.writer.write { db in
                            for word in words { try EngineAlerts.raise(store: self, db: db, text: word.text, now: now, reason: word.reason, scope: .company(companyId)) }
                        }
                    }
                    do {
                        if new == head {
                            try tell()
                            // The owner took the folder out on `main` itself: nothing moves here.
                            if let recorded, recorded != head { try git.takeRecordedEngineFilesOut(of: recorded, for: head) }
                        } else {
                            // `setMain` takes main's lock itself: a nested take would wait on this one, so the swap runs here.
                            guard try git.swapMainLocked(to: new, expecting: head, recorded: recorded, beforeMove: tell, rootBehind: { behind = "\($0)" }) else {
                                throw WorkError.conflict("main of \(name) moved while it was being adopted; look at it and try again")
                            }
                        }
                    } catch {
                        // Only when git says where `main` is: a word that proves untrue harms nobody, one that is missing may.
                        if let at = try? git.surely(headOf: GitWorkspace.mainRef), at != new || new == head {
                            bestEffort("taking back what was said of a main that did not move") {
                                try writer.write { db in try resolveEngineAlerts(db, reasons: words.map(\.reason), now: now) }
                            }
                        }
                        throw error
                    }
                }
                if let behind { words.append((Self.rootFilesAlertReason(companyId), rootBehindText(company, at: target, why: behind, git: git))) }
                let who = sender == .owner ? "the owner" : "the engine"
                do {
                    try writer.write { db in
                        try finalizeMainCommit(db, companyId: companyId, commit: target)
                        try resolveEngineAlerts(db, reasons: [Self.mainAlertReason(companyId)] + heads.filter { $0 != target }.map { Self.mainEngineNamesReason(companyId, $0) }, now: now)
                        try ActivityEvent(companyId: companyId, agentId: nil, turnId: nil, kind: .merge,
                                          text: "main adopted at \(target.prefix(7)) by \(who)", createdAt: now).insert(db)
                        try Self.recordMainAcceptance(db, companyId: companyId, commit: target, kind: "adopted",
                                                      actor: sender == .owner ? "owner" : "engine", now: now)
                        if behind != nil, let word = words.last {
                            try setMergeHold(db, companyId: companyId, reason: "\(Self.rootBehindHoldPrefix) when main was adopted at \(target.prefix(7))")
                            try resolveEngineAlerts(db, reasons: [word.reason], now: now)
                            try EngineAlerts.raise(store: self, db: db, text: word.text, now: now, reason: word.reason, scope: .company(companyId))
                        }
                    }
                } catch {
                    throw WorkError.conflict("main of \(name) is at \(target.prefix(7)) now, but Brahma could not record that (\(Self.flat("\(error)", max: 200))). "
                        + "It takes that main for one it does not know: it puts the recorded one back, and its notice names the ref that keeps this one. Then run this again.")
                }
                for word in words { told(word.text) }
                return .adopted(head: target)
            }
        } catch let error as GitError {
            if case .failed(_, _, let stderr) = error { throw WorkError.conflict("could not \(command) main of \(name): \(Self.flat(stderr, max: 300))") }
            throw error
        }
    }

    /// What the owner reads when an adopt took a head out of `main`: how much, the ref that keeps it, and the way back. A head that tracks one
    /// of the engine's own folders cannot be adopted as it is: its way back is the take-out of that ref.
    static func leftMainText(_ left: GitWorkspace.LeftMain, now head: String, company: Company) -> String {
        let one = left.commits == 1, them = one ? "it" : "them", ref = left.ref, pr = company.landing == .pr
        let text = "\(flat(company.name, max: 100)): \(left.commits) commit\(one ? "" : "s") left main when it was adopted at \(head.prefix(7)): "
            + "main was at \(left.head.prefix(7)). \(one ? "It is" : "They are") kept under \(ref). "
        let again = "(that is an adopt too, and what then leaves main is kept the same way)"
        guard left.engineNames.isEmpty else {
            let shown = left.engineNames.prefix(3).map { flat($0, max: 40) }.joined(separator: " and ")
            return text + "\(one ? "It has" : "They have") \(shown) among \(one ? "its" : "their") files, which is Brahma's own folder and never part of main. "
                + "To bring \(them) back without it, run \(takeOutCommand(company, ref)) "
                + (pr ? "(it prints the line that pushes \(them) for a pull request)." : "\(again).")
        }
        if pr {
            return text + "The local main of this company follows the remote's, so to bring \(them) back make a branch in the main checkout "
                + "(git branch <name> \(ref)), push it and open a pull request."
        }
        return text + "To bring \(them) back, run brahma merge adopt-main \(SecretGate.shellQuoted(company.slug)) \(ref) \(again)."
    }

    /// The one guard for making `main`'s head the record, shared by `adoptMain` and 3a's `acceptMainCommit` (round 2): refused
    /// while a merge batch is open (its journal owns `main`), when there is no `main` or it names no commit, and when `main`
    /// is a symbolic ref (never the engine's). Returns the head. Read under main's lock by `adoptMain`.
    func adoptableMainHead(companyId: String, name: String, git: GitWorkspace, command: String = "adopt") throws -> String {
        guard try openMergeBatches(companyId: companyId).isEmpty else {
            throw WorkError.conflict("a merge batch of \(name) is open; wait for it to finish (brahma merge \(name)), then \(command) main")
        }
        guard let head = try git.head(of: GitWorkspace.mainRef) else { throw WorkError.conflict("\(name) has no main branch, or its main names no commit") }
        guard try !git.mainIsSymbolic() else {
            throw WorkError.conflict("main of \(name) is a symbolic ref, which Brahma will not \(command); make it a plain branch first")
        }
        return head
    }

    /// A restore the engine has not taken up names the company: an unconsumed `restoreEvent` with a `restoreMain` row for it, and
    /// the marker (`<home>/run/restored-at`) naming that nonce (a nonce with no such marker can never be taken up and does not
    /// hold the guard). The restore step decides `main` first (C1).
    func restorePending(companyId: String, paths: BrahmaPaths) throws -> Bool {
        let nonces = try writer.read { db -> [String] in
            guard try db.tableExists("restoreEvent"), try db.tableExists("restoreMain") else { return [] }
            return try String.fetchAll(db, sql: """
                SELECT e.nonce FROM restoreEvent e JOIN restoreMain m ON m.nonce = e.nonce WHERE e.consumedAt IS NULL AND m.companyId = ?
                """, arguments: [companyId])
        }
        guard !nonces.isEmpty else { return false }
        // Only a marker the restore step would take up (`RestoreMarker.read`: a regular private file naming this nonce) holds
        // the guard; a stray, stale or malformed marker does not (N1).
        guard case .nonce(let named) = RestoreMarker.read(BackupService.restoreMarker(paths: paths)) else { return false }
        return nonces.contains(named)
    }

    /// The main guard found no record of `main` (B6): one owner alert (3a's `mainAlertReason` key, so the queue's `checkMain` and
    /// this never tell twice; `adoptMain` closes it), scoped to the company. Nothing is adopted.
    func raiseMainUnrecordedAlert(company: Company, now: Date) throws {
        let reason = Self.mainAlertReason(company.id)
        let open = try writer.read { db in
            try Ask.filter(Column("kind") == AskKind.engineAlert && Column("status") == AskStatus.pendingOwner.rawValue
                           && Column("subjectId") == Store.engineAlertKey(reason) && Column("companyId") == company.id).fetchCount(db)
        }
        guard open == 0 else { return }
        let name = Self.flat(company.name, max: 100)
        try EngineAlerts.raise(store: self, text: "The main branch of \(name) has no recorded head: Brahma adopts nothing by itself. "
            + "It starts no new work and merges nothing there until you have reviewed main and accepted it: brahma merge adopt-main \(name)",
            now: now, reason: reason, scope: .company(company.id))
    }

    /// The main guard is about to put `main` back (`GitWorkspace.restoreMain`, `say`): the company's feed and one owner notice, written before
    /// `main` moves, because from then on nothing else names the refs that keep the other tip. Returns what takes them back when `main` stayed.
    func sayMainRestored(company: Company, restore: GitWorkspace.ForeignRestore, recorded: String, now: Date) throws -> () -> Void {
        let name = Self.flat(company.name, max: 100)
        let text = "main was changed outside the merge queue; restored to \(recorded.prefix(7)), the other tip is saved as \(restore.ref)"
        let back = restore.engineNames.isEmpty ? "brahma merge adopt-main \(SecretGate.shellQuoted(company.slug)) \(restore.ref)" : Self.takeOutCommand(company, restore.ref)
        let (event, notice) = try writer.write { db -> (Int64, Int64) in
            try ActivityEvent(companyId: company.id, agentId: nil, turnId: nil, kind: .merge, text: text, createdAt: now).insert(db)
            let event = db.lastInsertedRowID
            try notifyOwner(db: db, companyId: company.id, kind: .system, urgency: .normal, title: "main restored",
                            body: "\(name): \(text) (\(restore.ref) is \(restore.savedCommit)). \(restore.staged.map { Self.stagedText($0) + " " } ?? "")"
                                + "If that change was yours, run \(back)",
                            now: now)
            return (event, db.lastInsertedRowID)
        }
        return { [self] in
            bestEffort("taking back the notice of a restore that did not happen") {
                try writer.write { db in
                    try db.execute(sql: "DELETE FROM activityEvent WHERE id = ?", arguments: [event])
                    try db.execute(sql: "DELETE FROM ownerNotice WHERE id = ?", arguments: [notice])
                }
            }
        }
    }

    /// The rest, once `main` is back: with the root checkout off
    /// `main`, 3a's one self-resolving alert that it is on another ref. A root on `main` that could not be reset, for files in
    /// it that cannot be saved or because git failed there, holds the queue (its other files would be quarantined as the owner's) and the
    /// alert says which and what to do. 3a's "main changed outside Brahma" alert, if open, is
    /// closed: `main` is the record again. Nothing here throws: the restore is done and told.
    func reportMainRestored(company: Company, restore: GitWorkspace.ForeignRestore, recorded: String, now: Date) {
        bestEffort("closing the alert about a main that is restored") {
            try writer.write { db in try resolveEngineAlerts(db, reasons: [Self.mainAlertReason(company.id)], now: now) }
        }
        guard !restore.refused.isEmpty || restore.behind != nil else {
            if !restore.rootReset { bestEffort("telling that the root is not on main") { try raiseMainHeadAlert(company: company, ref: restore.rootRef.map { Self.flat($0, max: 200) }, now: now) } }
            return
        }
        let git = gitWorkspace(root: URL(fileURLWithPath: company.workspacePath, isDirectory: true), companyId: company.id)
        bestEffort("holding the merge queue while the root has not followed main") {
            try setMergeHold(companyId: company.id, reason: "\(Self.rootBehindHoldPrefix) when main was restored to \(recorded.prefix(7)); "
                + "its files still hold the other tip", now: now)
        }
        bestEffort("telling the owner why the root did not follow main") {
            guard restore.refused.isEmpty else {
                return try raiseRootFilesAlert(company: company, names: git.refusedNames(restore.refused, max: 20), restoredTo: recorded, savedAs: restore.ref, now: now)
            }
            let saved = restore.stagedUnsaved ? " (the files are in \(restore.ref), but what you staged and have in no file, or were merging, is saved nowhere: commit it and give that commit a branch before anything else)"
                : " (your changes are in \(restore.ref))"
            let text = rootBehindText(company, at: recorded, why: restore.behind ?? "", saved: saved, git: git)
            try writer.write { db in
                try resolveEngineAlerts(db, reasons: [Self.rootFilesAlertReason(company.id)], now: now)
                try EngineAlerts.raise(store: self, db: db, text: text, now: now, reason: Self.rootFilesAlertReason(company.id), scope: .company(company.id))
            }
        }
    }

    /// Owner-only (`brahma main accept`, and the owner's approval of the engine's quarantine ask: `ownerDecide`; no app action
    /// calls it today). Both forms pass `adoptableMainHead` (no open batch, a plain `main` that names a commit), the guard
    /// `adopt-main` uses.
    /// - Without `ref`: the owner has reviewed `main` and accepts its current head: exactly `adoptMain(by: .owner)`.
    /// - With a quarantine ref (`refs/brahma/quarantine/<stamp>`, or just `<stamp>`): the commit the engine recorded on its
    ///   own quarantine ask for that ref (never what the ref holds now) is merged into `main` as an engine-recorded merge
    ///   (`mainCommit` advances), and a pending ask is settled `approved` (with `note`, when given), which releases the merge
    ///   step. An ask already decided (rejected, expired, or approved by an older engine that merged nothing) is not left
    ///   stranded: its recorded commit is merged all the same, and the result says how the ask stands. A ref with no such
    ///   ask (one an agent made, or an ask an agent filed) is refused. A ref that no longer points at the recorded commit is
    ///   refused and flagged to the owner (an engine alert): what the owner was shown is not what the ref holds. Accepting a
    ///   quarantine that is already merged changes nothing (`alreadyMerged`).
    @discardableResult
    public func acceptMainCommit(companyId: String, ref: String? = nil, note: String? = nil, owner: OwnerPrincipal,
                                 told: (String) -> Void = { _ in }) throws -> MainAcceptance {
        try ProcessRole.refuseInAgentProcess()  // FW-B1 re-review I-1: the owner principal (it bypasses ownerDecide otherwise)
        guard let company = try company(id: companyId) else { throw WorkError.notFound("no such company") }
        let git = gitWorkspace(root: URL(fileURLWithPath: company.workspacePath, isDirectory: true), companyId: company.id)
        guard let ref else {
            // Round 2: the same guarded path as `brahma merge adopt-main` (one copy of the rules: `adoptableMainHead`).
            return MainAcceptance(head: try adoptMain(companyId: companyId, by: .owner, commit: nil, now: Store.now(), command: "accept", told: told), ask: nil, alreadyMerged: false)
        }
        let raw = ref.trimmingCharacters(in: .whitespacesAndNewlines)
        let full = PathBytes.hasPrefix(raw, GitWorkspace.quarantinePrefix) ? raw : GitWorkspace.quarantinePrefix + raw
        guard GitWorkspace.isQuarantineRef(full) else {
            throw WorkError.invalid("\(Self.flat(raw, max: 80)) is not a quarantine ref (refs/brahma/quarantine/<yyyyMMdd-HHmmss>)")
        }
        let name = Self.flat(company.name, max: 100)
        _ = try adoptableMainHead(companyId: companyId, name: name, git: git, command: "accept")
        // The engine's own ask for this ref, and the commit it recorded there (subject and payload must agree).
        let asks = try writer.read { db in try engineQuarantineAsks(db, companyId: companyId, ref: full) }
        func recorded(_ ask: Ask) -> String? {
            guard let sha = ask.subjectId.flatMap({ PathBytes.dropping($0, prefix: "quarantine:\(full)@") }) else { return nil }
            guard sha.range(of: "^[0-9a-f]{40}([0-9a-f]{24})?$", options: .regularExpression) != nil,
                  ask.payload?.proposal?.contains(sha) == true else { return nil }
            return sha
        }
        let pinned = asks.filter { recorded($0) != nil }
        guard let ask = pinned.first(where: { Self.openAskStatuses.contains($0.status.rawValue) }) ?? pinned.first,
              let commit = recorded(ask) else {
            throw WorkError.conflict("no quarantine ask from Brahma is waiting for \(full); only a quarantine the engine made and asked you about can be accepted")
        }
        let open = Self.openAskStatuses.contains(ask.status.rawValue)
        if !open, let head = try git.head(of: GitWorkspace.mainRef), try git.isAncestor(commit, of: head) {
            return MainAcceptance(head: head, ask: ask, alreadyMerged: true)    // already accepted and merged
        }
        try checkMain(company: company, git: git)
        guard let expected = try self.company(id: companyId)?.mainCommit else { throw WorkError.conflict(Self.mainChangedMessage) }
        var pending: String?
        let now = Store.now()
        // The record, the activity and the ask's settlement, written while main's lock is still held (I1: the main guard's
        // restore re-reads the record under that lock).
        let record: (String) throws -> Void = { head in
            try self.writer.write { db in
                try self.finalizeMainCommit(db, companyId: companyId, commit: head)
                let earlier = open ? "" : " (\(ask.ref) was \(ask.status.rawValue) earlier)"
                try ActivityEvent(companyId: companyId, agentId: nil, turnId: nil, kind: .work,
                                  text: "the owner accepted \(full) (\(commit.prefix(12))) into main at \(head.prefix(7))\(earlier)",
                                  createdAt: now).insert(db)
                try Self.recordMainAcceptance(db, companyId: companyId, commit: head, kind: "accepted", actor: "owner", now: now)
                guard var current = try Ask.fetchOne(db, key: ask.id), Self.openAskStatuses.contains(current.status.rawValue) else { return }
                current.ownerNote = note.map { Self.flat($0, max: Self.maxAskField) }
                    ?? "accepted with brahma main accept; \(commit.prefix(12)) merged into main at \(head.prefix(7))"
                current.ownerDecidedAt = now
                try self.settle(db, ask: &current, status: .approved, decidedBy: "owner", tellRequesterToo: false, now: now)
            }
        }
        let outcome: GitWorkspace.QuarantineOutcome
        do {
            outcome = try git.mergeQuarantine(ref: full, commit: commit, expectedMain: expected, recordPending: { next in
                // N4: the same guard again under main's lock, before the pending head is written and `main` moves (a batch
                // claimed since the check above owns `main` from its journal row on).
                _ = try self.adoptableMainHead(companyId: companyId, name: name, git: git, command: "accept")
                try self.setPendingMainCommit(companyId: companyId, next)
                pending = next
            }, recordMerged: record)
        } catch let error as GitError {
            if let pending { try? clearPendingMainCommit(companyId: companyId, ifEqual: pending) }
            if case .failed(_, _, let stderr) = error { throw WorkError.conflict("could not accept \(full): \(Self.flat(stderr, max: 300))") }
            throw error
        }
        switch outcome {
        case .refMoved(let current):
            let now7 = current.map { "it now points at \($0)" } ?? "it was deleted"
            let text = "\(company.name): \(full) moved after Brahma asked you about it (\(now7); Brahma recorded \(commit)). "
                + "Nothing was merged. Review the recorded commit with: git --no-replace-objects diff \(expected) \(commit)"
            try writer.write { db in
                try EngineAlerts.raise(store: self, db: db, text: text, now: now, reason: Self.quarantineMovedAlertReason(companyId),
                                       scope: .company(companyId))
            }
            throw WorkError.conflict("\(full) moved since Brahma recorded it (\(now7); recorded \(commit.prefix(12))); nothing was merged")
        case .merged(let head):
            // Recorded by `recordMerged` under main's lock (also when `main` already held the commit).
            return MainAcceptance(head: head, ask: try self.ask(id: ask.id) ?? ask, alreadyMerged: false)
        }
    }

    /// The quarantine ref an ask is the engine's own quarantine ask for (requester `system`, kind `other`, category
    /// `engine-code`, subject `quarantine:<ref>@<sha>`); nil for any other ask, an agent's look-alike included.
    public static func quarantineRef(of ask: Ask) -> String? {
        guard ask.requesterId == "system", ask.kind == .other, ask.category == quarantineCategory,
              let subject = ask.subjectId, subject.hasPrefix("quarantine:"), let at = subject.lastIndex(of: "@") else { return nil }
        let ref = String(subject[subject.index(subject.startIndex, offsetBy: "quarantine:".count)..<at])
        return GitWorkspace.isQuarantineRef(ref) ? ref : nil
    }
}

/// What the owner's accept of `main` came to (`Store.acceptMainCommit`).
public struct MainAcceptance: Sendable {
    /// `main`'s head afterwards.
    public var head: String
    /// The engine's quarantine ask the accept was for, as it stands now; nil when the current head was accepted.
    public var ask: Ask?
    /// The quarantined commit was already in `main`: nothing was merged.
    public var alreadyMerged: Bool
}
