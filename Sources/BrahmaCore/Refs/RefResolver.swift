import Foundation
import GRDB
import BrahmaSafety

/// Refs resolved for one reader (design §1.3, §4.2): the access decision first (`RefAccess`), then the object's
/// engine-derived title, subtitle and size from its data source (git through `SafeGit`, `.brahma` places through `SafeFS`,
/// rows through the store). Anything but `.full` leaves with only its kind and a fresh opaque handle.
extension Store {
    public func resolveRef(_ ref: WorkRef, for reader: Reader, companyId: String) throws -> ResolvedRef {
        try resolveDetailed(ref, reader: reader, companyId: companyId, messageRefId: nil).resolved
    }

    /// `ref` as it is stored with a share: `rev` set to the commit the branch head (or the verified sha) names for committed
    /// files, diffs and commits, and the status at share time in `params["was"]` for items, asks, agents and previews (plus
    /// `params["main"]`, the main commit, for previews). A reader that can't read the ref in full can't pin it
    /// (`WorkError.forbidden`): a share never widens access.
    ///
    /// Plan C2a: what can change under a share is frozen.
    /// - An `@worktree` file, or a file of an allowlisted `.brahma` place, is written to git as a blob from the bytes `SafeFS`
    ///   checked (`hashObject`), and `refs/brahma/shares/<messageRefId>` points at it: `rev` is the blob, `params["share"]` the
    ///   ref's id. It opens after the worktree and the branch are gone.
    /// - An `@worktree` diff becomes a vault snapshot (`snapshots/<id>.patch`, a `refSnapshot` row keyed by `messageRefId`;
    ///   `params["snapshot"]` its id), which needs the data home (`paths`); a committed diff's patch goes into the diff cache.
    /// - A private lab or notes file is never pinned (git is company-readable): it is shared as a snapshot
    ///   (`snapshotPrivateFile`, `WorkError.invalid`).
    /// - Taint at pin time: a pin made by a session that read outside content (ML's `currentTaint`), or of tainted `@worktree`
    ///   content (`refTaint`'s rules), carries `params["taint"] = <source>` (`refTaint`: tainted; provenance
    ///   `.external("tainted-session:<source>")`).
    /// - Plan C2b: the secret gate (`SecretGate.check`, with `knownValues` and `archives`) runs before git or the vault sees a
    ///   byte. A stored secret's value (raw, encoded or in an archive member) refuses the pin (`WorkError.invalid("<ref>
    ///   contains a stored secret (line n); remove it before sharing")`, an engine alert, the value never echoed), and so
    ///   does an archive that can't be scanned. A secret pattern in a text file makes the share a redacted copy instead: a
    ///   new `F-<n>` in the vault (`secretScan = redacted`, the file's access class, `sourceDetail` = the file's canonical
    ///   ref, which the owner's `viewOriginal` reads), returned as `WorkRef(kind: .resource, id: "<n>")` with
    ///   `params["source"]` (and `params["taint"]`); the worktree blob is never hashed into git and no share ref is made. A
    ///   binary with a pattern is refused. A diff keeps only its redacted text (`params["redacted"] = "1"` when the gate
    ///   found a pattern in it).
    public func pinRef(_ ref: WorkRef, for reader: Reader, companyId: String, messageRefId: String,
                       knownValues: [(name: String, value: String)], paths: BrahmaPaths? = nil,
                       archives: (any ArchiveReader)? = nil) throws -> WorkRef {
        let r = try resolveDetailed(ref, reader: reader, companyId: companyId, messageRefId: messageRefId)
        guard r.resolved.visibility == .full, let company = r.company, let subject = r.subject else {
            throw WorkError.forbidden("there is no such ref you can read")
        }
        var pinned = r.pinned
        let workspace = URL(fileURLWithPath: company.workspacePath, isDirectory: true)
        var source: String?
        if case .agent(let id) = reader {
            source = try writer.read { db in try Self.currentTaint(db: db, agentId: id, home: paths?.home ?? dataHome) }
        }
        switch subject.record {
        case .file(let place) where place != nil:
            throw WorkError.invalid("a private lab or notes file is shared as a snapshot, not pinned")
        case .file where ref.rev == nil && (ref.isWorktree || (ref.branch == nil && PathBytes.hasPrefix(ref.id, ".brahma/"))):
            let fs = try SafeFS(workspace: workspace, ownHandle: nil)
            let file: SafeFile
            do {
                if let key = ref.itemKey, ref.isWorktree {
                    file = try fs.open(ref.id, inWorktree: key, maxBytes: SafeGit.maxBinaryBytes)
                } else {
                    file = try fs.open(workspacePath: ref.id, maxBytes: SafeGit.maxBinaryBytes)
                }
            } catch is SafeFSError {
                throw WorkError.forbidden("there is no such ref you can read")
            }
            // The secret gate before git sees a byte: the company-readable object store never holds a secret. These exact bytes
            // are scanned and hashed (never read again from the file).
            var data = try file.readAll()
            let ext = ArtifactKind.ext(of: ref.id)
            // C3b (Ruling 41): a PDF the owner vouched for is pinned as its flattened copy, never itself; (Ruling 48) in a turn's
            // server, the engine gates what needs a helper and its bytes are pinned.
            let gated = try gateRef(data, ext: ext, canonical: ref.canonical, companyId: companyId, ref: ref, reader: reader, purpose: .pin,
                                    archives: archives ?? UnavailableArchiveReader(), knownValues: knownValues, paths: paths)
            data = gated.data
            let verdict = gated.verdict
            if case .pattern(let label, _) = verdict {
                // A redacted copy in the vault, never a git blob.
                guard SecretGate.isRedactable(data, ext: ext) else { throw SecretGate.binaryRefusal(ref.canonical, label: label, what: "shared", knownValues: knownValues) }
                guard let paths else { throw WorkError.invalid("a redacted copy is kept in the vault; it needs the data home") }
                if ref.isWorktree, source == nil, let item = try writer.read({ db in try RefAccess.item(db, companyId, ref.itemKey ?? "") }) {
                    source = try contentSource(ref, item: item)
                }
                let provenance: Provenance
                switch reader {
                case .agent(let id): provenance = .agent(id)
                case .owner: provenance = .owner
                case .concierge: provenance = .engine
                }
                let fileName = PathBytes.components(ref.id).last ?? ref.id
                let redacted = try SecretGate.redactedCopy(data, ext: ext, canonical: ref.canonical, archives: archives ?? UnavailableArchiveReader(),
                                                           knownValues: knownValues, store: self)
                // C5b: a live worktree file is read under the live worktree rule, but its pinned copy (like every pin) keeps the
                // company class.
                let live = ref.isWorktree && ref.itemKey != nil
                let number = try vaultShareCopy(companyId: companyId, data: redacted,
                                                fileName: fileName, sourceDetail: Self.unpinned(ref).canonical, scope: live ? .company : subject.access,
                                                readerSet: live ? nil : subject.readerSet, futureHolders: live ? false : subject.futureHolders, provenance: provenance,
                                                taint: source, secretScan: .redacted, paths: paths, now: Store.now())
                var copy = WorkRef(kind: .resource, id: String(number))
                copy.params["source"] = Self.unpinned(ref).canonical
                if let source { copy.params["taint"] = source }
                return copy
            }
            let git = try refGit(workspace)
            let blob = try git.hashObject(data: data)
            try git.updateShareRef(messageRefId, to: blob)
            if refHooks.failAfterShareRef { throw SafeGitError.git("injected failure after the share ref was written") }
            pinned.rev = blob
            pinned.params["share"] = messageRefId
            // `@worktree` content keeps the taint it has now (the holder's session, the item's mark, the branch's commits).
            if ref.isWorktree, source == nil, let item = try writer.read({ db in try RefAccess.item(db, companyId, ref.itemKey ?? "") }) {
                source = try contentSource(ref, item: item)
            }
        case .diff(let item) where ref.isWorktree && ref.params["snapshot"] == nil:
            guard let paths else { throw WorkError.invalid("an uncommitted diff is kept as a vault snapshot; it needs the data home") }
            // C5b: against the compare's base (`main` by default: the merge base with main), resolved from engine records.
            // Plan S Task S10: the diff is the helper's.
            let git = try refGit(workspace)
            let base = try changesBases(companyId: companyId, item: item, compare: CompareMode(ref: ref) ?? .main, git: git).base
            let diff = try worktreeDiffBlocking(companyId: companyId, key: item.key, against: base, caller: reader)
            pinned.params["base"] = base
            // The gate (a stored value refuses), then only the redacted text is kept.
            let raw = Data(diff.patch.utf8)
            let verdict = try SecretGate.check(raw, ext: "patch", canonical: ref.canonical, archives: UnavailableArchiveReader(),
                                               knownValues: knownValues, store: self, companyId: companyId)
            if case .pattern = verdict { pinned.params["redacted"] = "1" }
            let taint = try source ?? contentSource(ref, item: item)
            let id = UUID().uuidString
            let vault = Vault(paths: paths, companyId: companyId, content: ContentVault(paths: paths))
            let data = try SecretGate.redactedCopy(raw, ext: "patch", canonical: ref.canonical, archives: UnavailableArchiveReader(),
                                                   knownValues: knownValues, store: self)
            let written = try vault.write(data, area: .snapshots, name: "\(id).patch")
            do {
                try writer.write { db in
                    try RefSnapshot(id: id, companyId: companyId, kind: RefSnapshot.worktreeDiff, cacheKey: messageRefId,
                                    vaultPath: written.path, sha256: written.sha256, bytes: data.count, tainted: taint != nil,
                                    taintReason: taint.map(Self.sessionReason), createdAt: Store.now()).insert(db)
                }
            } catch {
                try? vault.remove(written.path)
                throw error
            }
            pinned.params["snapshot"] = id
        case .file:
            // A committed file: nothing is written, but a stored secret's value in it refuses the share (C2b). One over the
            // binary cap is not read here (open_ref shows it as metadata only).
            // A ref pinned before (a share's blob) is read from its blob.
            if let sha = pinned.rev {
                let git = try refGit(workspace)
                let data: Data?
                if ref.params["share"] != nil {
                    data = try git.catBlob(sha, binary: true)
                } else {
                    data = try git.blobSize(rev: sha, path: ref.id) <= SafeGit.maxBinaryBytes ? try git.catFile(rev: sha, path: ref.id, binary: true) : nil
                }
                if let data {
                    // C3b (Ruling 41): a vouched PDF passes only as its flattened copy (what `openRef` serves); (Ruling 48) the
                    // engine gates it for a turn's server.
                    _ = try gateRef(data, ext: ArtifactKind.ext(of: ref.id), canonical: Self.unpinned(ref).canonical, companyId: companyId,
                                    ref: pinned, reader: reader, purpose: .checkCommitted, archives: archives ?? UnavailableArchiveReader(),
                                    knownValues: knownValues, paths: paths)
                }
            }
        case .commit:
            if let sha = pinned.rev {
                let shown = try refGit(workspace).show(commit: sha)
                _ = try SecretGate.check(Data("\(shown.subject)\nAuthor: \(shown.author)\n\n\(shown.diff.patch)".utf8), ext: "patch",
                                         canonical: Self.unpinned(ref).canonical, archives: UnavailableArchiveReader(),
                                         knownValues: knownValues, store: self, companyId: companyId)
            }
        case .diffRange:
            // C5b: two verified revs; the gate runs over the patch (nothing is written for it).
            if let head = pinned.rev, let base = pinned.params["from"] {
                let raw = try refGit(workspace).diff(base: base, head: head, path: nil).patch
                _ = try SecretGate.check(Data(raw.utf8), ext: "patch", canonical: Self.unpinned(ref).canonical,
                                         archives: UnavailableArchiveReader(), knownValues: knownValues, store: self, companyId: companyId)
            }
        case .diff where !ref.isWorktree && paths == nil:
            if let head = pinned.rev {
                let git = try refGit(workspace)
                let raw = try git.diff(base: try pinned.params["base"] ?? git.mergeBase("main", head), head: head, path: ref.params["file"]).patch
                _ = try SecretGate.check(Data(raw.utf8), ext: "patch", canonical: Self.unpinned(ref).canonical,
                                         archives: UnavailableArchiveReader(), knownValues: knownValues, store: self, companyId: companyId)
            }
        case .diff where !ref.isWorktree:
            // The patch as shared, kept in the vault's diff cache (verified by its hash when read).
            if let paths, let head = pinned.rev {
                let git = try refGit(workspace)
                _ = try cachedDiff(companyId: companyId, git: git, base: try pinned.params["base"] ?? git.mergeBase("main", head), head: head,
                                   file: ref.params["file"], vault: Vault(paths: paths, companyId: companyId, content: ContentVault(paths: paths)),
                                   taint: try refTaint(pinned, companyId: companyId), knownValues: knownValues,
                                   canonical: Self.unpinned(ref).canonical)
            }
        default:
            break
        }
        if let source { pinned.params["taint"] = source }
        return pinned
    }

    /// The source of the item's lease holder's session taint now, if any.
    func holderSource(item: WorkItem) throws -> String? {
        try writer.read { db in
            guard let holder = try Self.leaseHolderId(db: db, itemId: item.id) else { return nil }
            return try Self.currentTaint(db: db, agentId: holder, home: dataHome)
        }
    }

    /// Plan C Task C4b: what a `fact:<query>` or `sprint:<n>` ref reads, live: the answer (`FactsResolver.answer(for:)`)
    /// evaluated now for `reader`, as `FactsResolver.lines` prints it (gated with `knownValues`), under its header; a query
    /// that is no fact (or a reader it doesn't resolve for) reads the same text as an empty answer would.
    func liveFactBody(_ ref: WorkRef, reader: Reader, companyId: String, knownValues: [(name: String, value: String)]) throws -> String {
        let gate = GlobalSearch.TextGate(knownValues: knownValues)
        guard let answer = try FactsResolver(store: self).answer(for: ref, companyId: companyId, reader: reader, now: Store.now(), gate: gate)
        else { return "No answer." }
        // Fix round 1 (I-3): gated as the assembled text.
        return FactsResolver.block(answer, tz: ownerTimeZone(), gate: gate, wrap: { $0 }).joined(separator: "\n")
    }

    // MARK: Resolution

    /// A resolution with what `openRef` and `pinRef` read next: the subject (for `.full` only), the company and the reader's
    /// handle.
    struct Resolution {
        var resolved: ResolvedRef
        var pinned: WorkRef
        var subject: RefAccess.Subject? = nil
        var company: Company? = nil
        var readerHandle: String? = nil
    }

    /// What a `.full` object shows.
    private struct Details {
        var title: String
        var subtitle: String
        var bytes: Int? = nil
        var provenance: Provenance = .engine
        var tainted = false
        var taintReason: String? = nil
        var newer: WorkRef? = nil
        var state: RefState = .ok
        var pinned: WorkRef
    }

    private enum Outcome: Error { case missing, refused }

    func resolveDetailed(_ ref: WorkRef, reader: Reader, companyId: String, messageRefId: String?) throws -> Resolution {
        let opaqueId = StableHash.fnv1a64("\(companyId)\u{0}\(messageRefId ?? UUID().uuidString)")
        var ref = ref
        // Plan C Task C5b: `wt:@handle` is that agent's current lease worktree, `<KEY>:diff@worktree`; `.missing` without one.
        if ref.kind == .diff, ref.id.isEmpty, let handle = ref.params["wt"] {
            guard let key = try writer.read({ db in try RefAccess.worktreeTarget(db, companyId, handle: handle)?.key }) else {
                let r = ResolvedRef(ref: WorkRef(kind: ref.kind, id: ""), reader: reader, visibility: .missing, title: "", subtitle: "",
                                    bytes: nil, provenance: .engine, tainted: false, taintReason: nil, accessClass: .ownerOnly,
                                    newer: nil, state: .ok, opaqueId: opaqueId)
                return Resolution(resolved: r, pinned: r.ref)
            }
            ref = CompareMode.main.ref(key: key)
        }
        func blank(_ visibility: Visibility) -> Resolution {
            let r = ResolvedRef(ref: WorkRef(kind: ref.kind, id: ""), reader: reader, visibility: visibility, title: "", subtitle: "",
                                bytes: nil, provenance: .engine, tainted: false, taintReason: nil, accessClass: .ownerOnly,
                                newer: nil, state: .ok, opaqueId: opaqueId)
            return Resolution(resolved: r, pinned: r.ref)
        }
        let found: (decision: RefDecision, subject: RefAccess.Subject, company: Company, handle: String?)? = try writer.read { db in
            guard let company = try Company.fetchOne(db, key: companyId),
                  let ctx = try RefAccess.readerContext(reader, companyId: companyId, db: db, catalog: catalog),
                  let subject = try RefAccess.subject(ref, companyId: companyId, db: db) else { return nil }
            let handle = try ctx.agentId.flatMap { try RefAccess.handle(db, companyId, $0) }
            return (RefAccess.decide(ctx, subject), subject, company, handle)
        }
        guard let found else { return blank(.missing) }
        switch found.decision {
        case .refused: return blank(.refused)
        case .locked(let role): return blank(.locked(approverRole: role))
        case .allowed: break
        }
        var details: Details
        do {
            // A pin the owner purged (C2b): a tombstone, whatever is left of its bytes.
            if try isPurgedPin(ref, companyId: companyId) {
                details = Details(title: Self.safe(Self.unpinned(ref).canonical), subtitle: "purged by the owner", state: .purged, pinned: ref)
            } else {
                details = try self.details(ref, found.subject, company: found.company, reader: reader, readerHandle: found.handle)
            }
        } catch Outcome.refused {
            return blank(.refused)
        } catch is Outcome, is SafeGitError, is SafeFSError, is VaultError {
            return blank(.missing)
        }
        // Plan C2a: every kind carries the taint of the session that made it (`refTaint`), OR-ed into what the row says.
        let taint = try refTaint(ref, companyId: companyId)
        if taint.tainted {
            details.tainted = true
            details.taintReason = taint.reason
            // Ruling 16: an artifact tainted by its source, not only by its row, never shows its agent-written title either.
            // Ruling 44 (O19 fix round 3): nor does a release its version or a preview its path (a sprint's title is its number).
            switch found.subject.record {
            case .artifact(let a): details.title = "\(a.ref) (untrusted)"
            case .release: details.title = Self.safe("R-\(ref.id) (untrusted)")
            case .preview(let surface, _): details.title = Self.safe("\(WorkRef(kind: .preview, id: surface.name).canonical) (untrusted)")
            default: break
            }
        }
        if let source = ref.params["taint"] { details.provenance = .external("tainted-session:\(source)") }
        let resolved = ResolvedRef(ref: ref, reader: reader, visibility: .full, title: details.title, subtitle: details.subtitle,
                                   bytes: details.bytes, provenance: details.provenance, tainted: details.tainted,
                                   taintReason: details.taintReason, accessClass: found.subject.access, newer: details.newer,
                                   state: details.state, opaqueId: opaqueId)
        return Resolution(resolved: resolved, pinned: details.pinned, subject: found.subject, company: found.company,
                          readerHandle: found.handle)
    }

    private func details(_ ref: WorkRef, _ subject: RefAccess.Subject, company: Company, reader: Reader, readerHandle: String?) throws -> Details {
        let workspace = URL(fileURLWithPath: company.workspacePath, isDirectory: true)
        switch subject.record {
        case .file(let place):
            return try fileDetails(ref, workspace: workspace, companyId: company.id, ownHandle: place ?? readerHandle)
        case .diff(let item):
            return try diffDetails(ref, item: item, workspace: workspace, reader: reader)
        case .diffRange:
            // C5b: `diff:<sha>..<sha>`, each rev verified reachable from engine records.
            let git = try refGit(workspace)
            let refs = try reachabilityRefs(companyId: company.id)
            guard let from = ref.params["from"], let to = ref.params["to"] else { throw Outcome.missing }
            let base = try git.verifyRev(from, reachableFrom: refs), head = try git.verifyRev(to, reachableFrom: refs)
            let diff = try git.diff(base: base, head: head, path: nil)
            var pinned = ref
            pinned.params["from"] = base
            pinned.params["to"] = head
            pinned.rev = head
            return Details(title: "diff \(base.prefix(7))..\(head.prefix(7))", subtitle: Self.diffStat(diff), provenance: .agent("workspace"),
                           state: diff.truncated ? .tooLarge : .ok, pinned: pinned)
        case .commit:
            let git = try refGit(workspace)
            let sha = try git.verifyRev(ref.id, reachableFrom: try reachabilityRefs(companyId: company.id))
            let shown = try git.show(commit: sha)
            var pinned = ref
            pinned.rev = sha
            return Details(title: "commit \(sha.prefix(7))", subtitle: Self.diffStat(shown.diff), provenance: .agent("workspace"), pinned: pinned)
        case .item(let item, let owner):
            var pinned = ref
            pinned.params["was"] = item.status.rawValue
            // Ruling 44 (Plan X8 Task 7 fix round 1): a tainted item's title is withheld from every ref listing (`search`, cards).
            return Details(title: Self.safe("\(item.key) \(item.listedTitle)"),
                           subtitle: item.status.rawValue + (owner.map { " · @\($0)" } ?? ""),
                           tainted: item.carriesTaint, taintReason: item.carriesTaint ? "outside content" : nil, pinned: pinned)
        case .ask(let ask):
            var pinned = ref
            pinned.params["was"] = ask.status.rawValue
            // Ruling 44 (O19 fix round 2): as an item's, a tainted ask's title is withheld; `resolveDetailed` adds its taint.
            return Details(title: Self.safe("\(ask.ref) \(ask.listedTitle)"), subtitle: ask.status.rawValue,
                           provenance: ask.requesterId == "system" ? .engine : .agent(ask.requesterId), pinned: pinned)
        case .kb(let page, let section):
            let title = page.tainted ? "kb:\(page.path) (untrusted)" : page.title + (section.map { " · \($0)" } ?? "")
            let provenance: Provenance = page.ownerId == "owner" ? .owner : page.ownerId == "system" ? .engine : .agent(page.ownerId)
            return Details(title: Self.safe(title), subtitle: "kb · revision \(page.revision)", bytes: page.body.utf8.count,
                           provenance: provenance, tainted: page.tainted, taintReason: page.taintReason, pinned: ref)
        case .memory(let entry, let author):
            return Details(title: Self.safe("Memory \(entry.ref) · \(entry.type.rawValue) · @\(author)"), subtitle: entry.kind.rawValue,
                           bytes: entry.fact.utf8.count, provenance: Provenance(raw: entry.provenance) ?? .external(entry.provenance),
                           tainted: entry.tainted, taintReason: entry.taintReason, pinned: ref)
        case .resource(let r):
            let state: RefState = r.purgedAt != nil ? .purged : r.secretScan == .redacted ? .redacted : .ok
            return Details(title: r.tainted ? "\(r.ref) (untrusted)" : Self.safe(r.displayName),
                           subtitle: "\(r.ref) · \(r.fileKind ?? r.kind.rawValue)", bytes: r.purgedAt != nil ? nil : Int(r.bytes),
                           provenance: Self.resourceProvenance(r), tainted: r.tainted,
                           taintReason: r.taintReason, state: state, pinned: ref)
        case .artifact(let a):
            // 4a's title is agent-controlled: sanitized here; a tainted one is never shown (4a's digest rule; the source-derived
            // taint of ruling 16 hides it too, in `resolveDetailed`).
            return Details(title: a.tainted ? "\(a.ref) (untrusted)" : Self.safe(a.title), subtitle: "\(a.ref) · \(a.kind.rawValue)",
                           bytes: Int(clamping: a.bytes), provenance: a.provenance, tainted: a.tainted,
                           taintReason: a.tainted ? a.taintReason ?? "outside content" : nil, pinned: ref)
        case .preview(let surface, let status):
            var pinned = ref
            pinned.params["was"] = (status ?? .idle).rawValue
            if let main = try? refGit(workspace).head("main") { pinned.params["main"] = main }
            let viewport = ref.params["viewport"].map { " · \($0)" } ?? ""
            return Details(title: Self.safe("preview \(surface.name)\(ref.params["path"] ?? "")"),
                           subtitle: (status ?? .idle).rawValue + viewport, pinned: pinned)
        case .run(let run, let key):
            let exit = run.exitCode.map { " · exit \($0)" } ?? ""
            return Details(title: "run · \(key)", subtitle: run.status.rawValue + exit, pinned: ref)
        case .release(let version, let status):
            return Details(title: Self.safe("Release \(version)"), subtitle: Self.safe(status), pinned: ref)
        case .message(let m, let channel):
            let place = channel.kind == .dm ? "DM" : "#\(channel.name)"
            let provenance: Provenance = m.senderId == "owner" ? .owner : m.senderId == "system" ? .engine : .agent(m.senderId)
            return Details(title: (ref.kind == .thread ? "Thread in " : "Message in ") + place, subtitle: Self.safe(m.text),
                           bytes: m.text.utf8.count, provenance: provenance, tainted: m.taintedOrigin || m.fromTaintedSession,
                           taintReason: m.taintedOrigin || m.fromTaintedSession
                               ? Self.sessionReason(m.taintSource ?? "outside content") : nil, pinned: ref)
        case .agent(let agent):
            var pinned = ref
            pinned.params["was"] = agent.state.rawValue
            return Details(title: "@\(agent.name)", subtitle: "\(agent.role) · \(agent.state.rawValue)", pinned: pinned)
        case .channel(let channel, let members):
            return Details(title: "#\(channel.name)", subtitle: members == 1 ? "1 member" : "\(members) members", pinned: ref)
        case .sprint(let sprint):
            return Details(title: "Sprint \(sprint.number)", subtitle: sprint.status.rawValue, pinned: ref)
        case .fact:
            return Details(title: Self.safe(ref.id), subtitle: "fact", pinned: ref)
        }
    }

    // MARK: Files and diffs

    /// C6 fix round 1 (C1 refinement): owner provenance comes only from an owner-drop record (ML's `addResources` through a drop
    /// context); a share copy (`addedVia = share`, a redacted copy or a snapshot an agent's share made) is never the owner's,
    /// whatever its row says, and a value that doesn't parse is outside content. Both decode out of process.
    static func resourceProvenance(_ r: Resource) -> Provenance {
        guard let p = Provenance(raw: r.provenance) else { return .external(r.provenance) }
        if p == .owner, r.addedVia == "share" { return .agent("workspace") }
        return p
    }

    /// Controller Ruling C6-1: workspace content is agent-made, whoever committed it (an agent's turn, or the owner through an
    /// agent's branch), so the app decodes it only out of process. A live worktree file or diff is its lease holder's
    /// (`.agent(<holder id>)`), a private `.brahma` place its owner's, and every committed blob, diff or commit
    /// `.agent("workspace")`. Owner provenance is reserved for a resource the owner dropped (`Resource.provenance`), recorded
    /// by the engine. Anything unknown falls back to the workspace (fail closed).
    func workspaceProvenance(itemKey: String?, isWorktree: Bool, companyId: String, ownHandle: String? = nil) -> Provenance {
        if let ownHandle, let id = try? writer.read({ db in
            try String.fetchOne(db, sql: "SELECT id FROM agent WHERE companyId = ? AND name = ?", arguments: [companyId, ownHandle])
        }) { return .agent(id) }
        if isWorktree, let key = itemKey, let lease = try? lease(companyId: companyId, key: key), let agent = try? agent(id: lease.agentId),
           agent.companyId == companyId {
            return .agent(agent.id)
        }
        return .agent("workspace")
    }

    private func fileDetails(_ ref: WorkRef, workspace: URL, companyId: String, ownHandle: String?) throws -> Details {
        let title = Self.safe(ref.id + (ref.range.map { $0.start == $0.end ? ":\($0.start)" : ":\($0.start)-\($0.end)" } ?? ""))
        let language = Self.language(of: ref.id)
        let place = RefAccess.privatePlace(ref)
        let provenance = workspaceProvenance(itemKey: ref.itemKey, isWorktree: ref.isWorktree, companyId: companyId, ownHandle: place)
        // A pinned worktree or `.brahma` file (C2a): the blob its share ref holds, whatever happened to the file since.
        if let share = ref.params["share"], let blob = ref.rev {
            let git = try refGit(workspace)
            guard try git.shareTarget(share) == blob else { throw Outcome.missing }
            let data = try git.catBlob(blob, binary: true)
            let subtitle = "\(Self.lines(Self.lineCount(data))) · \(language)" + (ref.isWorktree ? " · as shared" : "")
            return Details(title: title, subtitle: subtitle, bytes: data.count, provenance: provenance, pinned: ref)
        }
        // `.brahma` places (labs, notes, the allowlisted children) and live worktree files: the bytes SafeFS checked.
        if ref.isWorktree || (ref.branch == nil && ref.rev == nil && PathBytes.hasPrefix(ref.id, ".brahma/")) {
            let fs = try SafeFS(workspace: workspace, ownHandle: ref.isWorktree ? nil : ownHandle)
            let file: SafeFile
            do {
                if let key = ref.itemKey, ref.isWorktree {
                    file = try fs.open(ref.id, inWorktree: key, maxBytes: SafeGit.maxTextBytes)
                } else {
                    file = try fs.open(workspacePath: ref.id, maxBytes: SafeGit.maxTextBytes)
                }
            } catch SafeFSError.privateTo(_), SafeFSError.notAllowed {
                throw Outcome.refused
            }
            let subtitle = "\(Self.lines(Self.lineCount(try file.readAll()))) · \(language)" + (ref.isWorktree ? " · UNCOMMITTED" : "")
            return Details(title: title, subtitle: subtitle, bytes: file.size, provenance: provenance, pinned: ref)
        }
        let git = try refGit(workspace)
        let branch = ref.itemKey.map { "item/\($0)" } ?? "main"
        let sha: String
        if let rev = ref.rev {
            let refs = ref.itemKey != nil ? [branch] : try reachabilityRefs(companyId: companyId)
            // C3b: a commit a share pinned stays reachable through its share ref after its branch is merged and deleted.
            sha = try git.verifyRev(rev, reachableFrom: refs + (try pinShareRefs(ref, rev: rev, companyId: companyId)))
        } else {
            sha = try git.head(branch)
        }
        let size = try git.blobSize(rev: sha, path: ref.id)
        var state = RefState.ok
        var subtitle = "\(language) · @\(sha.prefix(7))"
        if size <= SafeGit.maxTextBytes {
            subtitle = "\(Self.lines(Self.lineCount(try git.catFile(rev: sha, path: ref.id, binary: false)))) · " + subtitle
        } else {
            state = .tooLarge
        }
        var newer: WorkRef?
        if ref.rev != nil, let head = try? git.head(branch) {
            if head != sha, let changed = try? git.logShas(range: "\(sha)..\(head)", path: ref.id), !changed.isEmpty {
                newer = ref
                newer?.rev = head
            }
        } else if ref.rev != nil, ref.itemKey != nil, (try? git.branchExists(branch)) == false, let main = try? git.head("main"),
                  (try? git.blobSize(rev: main, path: ref.id)) != nil {
            // C3b: the item's branch is gone (merged): what is newer is the file on `main`.
            newer = WorkRef(kind: .file, id: ref.id, rev: main, range: ref.range)
        }
        var pinned = ref
        pinned.rev = sha
        return Details(title: title, subtitle: subtitle, bytes: size, provenance: provenance, newer: newer, state: state, pinned: pinned)
    }

    private func diffDetails(_ ref: WorkRef, item: WorkItem, workspace: URL, reader: Reader) throws -> Details {
        let file = ref.params["file"]
        let title = Self.safe("\(item.key) diff" + (file.map { " · \($0)" } ?? ""))
        let provenance = workspaceProvenance(itemKey: item.key, isWorktree: ref.isWorktree && ref.params["snapshot"] == nil, companyId: item.companyId)
        // A pinned worktree diff (C2a): the vault snapshot taken when it was shared.
        if ref.isWorktree, let id = ref.params["snapshot"] {
            guard let snapshot = try writer.read({ db in
                try RefSnapshot.fetchOne(db, sql: """
                    SELECT * FROM refSnapshot WHERE companyId = ? AND id = ? AND kind = ? AND purgedAt IS NULL
                    """, arguments: [item.companyId, id, RefSnapshot.worktreeDiff])
            }) else { throw Outcome.missing }
            return Details(title: Self.safe(title + " (uncommitted, as shared)"), subtitle: "\(snapshot.bytes) bytes", bytes: snapshot.bytes,
                           provenance: provenance, tainted: snapshot.tainted, taintReason: snapshot.taintReason,
                           state: ref.params["redacted"] == "1" ? .redacted : .ok, pinned: ref)
        }
        let git = try refGit(workspace)
        if ref.isWorktree {
            // C5b: the base per compare mode (`main`: the merge base with main; `?vs=head`; `?vs=check`; `@r<n>..worktree`).
            let compare = CompareMode(ref: ref) ?? .main
            let base: String
            do { base = try changesBases(companyId: item.companyId, item: item, compare: compare, git: git).base } catch is WorkError { throw Outcome.missing }
            // Plan S Task S10: the diff is the helper's.
            let diff = try worktreeDiffBlocking(companyId: item.companyId, key: item.key, against: base, caller: reader)
            let files = diff.files.filter { file == nil || $0.path == file }
            let summary = Self.diffStat(files.map { (path: $0.path, added: $0.added, removed: $0.removed) })
            var pinned = ref
            pinned.params["base"] = base
            return Details(title: Self.safe(title + " (uncommitted)"), subtitle: summary, provenance: provenance,
                           state: diff.truncated ? .tooLarge : .ok, pinned: pinned)
        }
        if let from = ref.params["from"], let to = ref.params["to"] {
            // C5b: between two item revisions (engine records). A pin keeps the shas it was made with.
            let base: String, head: String
            if let rev = ref.rev, let pinnedBase = ref.params["base"] {
                let refs = ["item/\(item.key)"] + (try pinShareRefs(ref, rev: rev, companyId: item.companyId))
                head = try git.verifyRev(rev, reachableFrom: refs)
                base = try git.verifyRev(pinnedBase, reachableFrom: refs + ["main"])
            } else {
                let bases: (base: String, target: String?)
                do { bases = try changesBases(companyId: item.companyId, item: item, compare: .revisions(from: from, to: to), git: git) }
                catch is WorkError { throw Outcome.missing }
                guard let target = bases.target else { throw Outcome.missing }
                (base, head) = (bases.base, target)
            }
            let diff = try git.diff(base: base, head: head, path: file)
            var pinned = ref
            pinned.rev = head
            pinned.params["base"] = base
            return Details(title: Self.safe("\(item.key) diff \(from)..\(to)" + (file.map { " · \($0)" } ?? "")), subtitle: Self.diffStat(diff),
                           provenance: provenance,
                           state: diff.truncated ? .tooLarge : .ok, pinned: pinned)
        }
        let branch = "item/\(item.key)"
        // C3b: a pinned diff opens after its branch is merged and deleted (its share ref holds the commit).
        let current = try? git.head(branch)
        let pinnedHead = try ref.rev.map { try git.verifyRev($0, reachableFrom: [branch] + (try pinShareRefs(ref, rev: $0, companyId: item.companyId))) }
        guard let head = pinnedHead ?? current else { throw Outcome.missing }
        let base = try git.mergeBase("main", head)
        let diff = try git.diff(base: base, head: head, path: file)
        var newer: WorkRef?
        if ref.rev != nil, let current, current != head {
            newer = ref
            newer?.rev = current
        }
        var pinned = ref
        pinned.rev = head
        return Details(title: title, subtitle: Self.diffStat(diff), provenance: provenance, newer: newer, state: diff.truncated ? .tooLarge : .ok,
                       pinned: pinned)
    }

    /// Whether `ref` is a pin whose bytes the owner purged (`Store.purge`): its share's `messageRef` row is `purged` or a
    /// purge log names its share ref, or its vault snapshot row is purged. Bound to the company.
    func isPurgedPin(_ ref: WorkRef, companyId: String) throws -> Bool {
        let share = ref.params["share"], snapshot = ref.params["snapshot"]
        guard share != nil || snapshot != nil else { return false }
        return try writer.read { db in
            if let share {
                if try Bool.fetchOne(db, sql: """
                    SELECT EXISTS(SELECT 1 FROM messageRef WHERE companyId = ? AND id = ? AND state = 'purged')
                        OR EXISTS(SELECT 1 FROM purgeLog WHERE companyId = ? AND instr(gitRefs, ?) > 0)
                    """, arguments: [companyId, share, companyId, "\"\(SafeGit.sharesPrefix)\(share)\""]) == true { return true }
            }
            if let snapshot {
                if try Bool.fetchOne(db, sql: """
                    SELECT EXISTS(SELECT 1 FROM refSnapshot WHERE companyId = ? AND id = ? AND purgedAt IS NOT NULL)
                    """, arguments: [companyId, snapshot]) == true { return true }
            }
            return false
        }
    }

    /// C3b: the share refs (`refs/brahma/shares/<messageRef id>`) of this company's shares of the same item-branch file or
    /// diff pinned at a commit `rev` abbreviates: what keeps a shared commit reachable once its branch is gone. Engine records
    /// only (the rows' ids), newest first, at most 20.
    func pinShareRefs(_ ref: WorkRef, rev: String, companyId: String) throws -> [String] {
        guard ref.itemKey != nil || ref.kind == .diff, !ref.isWorktree else { return [] }
        let ids = try writer.read { db in
            try String.fetchAll(db, sql: """
                SELECT id FROM messageRef WHERE companyId = ? AND kind = ? AND refId = ? AND branch IS ? AND rev IS NOT NULL
                    AND substr(rev, 1, length(?)) = ? ORDER BY createdAt DESC, rowid DESC LIMIT 20
                """, arguments: [companyId, ref.kind.rawValue, ref.id, ref.branch, rev, rev])
        }
        return ids.compactMap { try? SafeGit.shareRef($0) }
    }

    /// `main` and the branches of the company's open items: what an agent-named sha must be reachable from.
    func reachabilityRefs(companyId: String) throws -> [String] {
        let keys = try writer.read { db in
            try String.fetchAll(db, sql: """
                SELECT key FROM workItem WHERE companyId = ? AND status IN ('inProgress', 'inReview', 'blocked')
                ORDER BY updatedAt DESC LIMIT 50
                """, arguments: [companyId])
        }
        return ["main"] + keys.map { "item/\($0)" }
    }

    /// Engine git over the company workspace; its captured output goes under the data home's `tmp` (never the process temp
    /// dir when the store has a data home).
    func refGit(_ workspace: URL) throws -> SafeGit {
        let timeout = refHooks.gitTimeout ?? SafeGit.timeout
        if let fake = refHooks.gitRunner { return SafeGit(workspace: workspace, runner: fake, timeout: timeout) }
        return SafeGit(workspace: workspace, runner: LiveGitRunner(tempRoot: try dataHomeTmp()), timeout: timeout)
    }

    func dataHomeTmp() throws -> URL? {
        guard let dataHome else { return nil }
        let tmp = dataHome.appending(path: "tmp", directoryHint: .isDirectory)
        try BrahmaPaths.ensurePrivateDirectory(tmp)
        return tmp
    }

    /// A fresh 0700 directory for one worktree diff, under the data home's `tmp`.
    func refTempDirectory() throws -> URL {
        let root = try dataHomeTmp() ?? FileManager.default.temporaryDirectory
        let dir = root.appending(path: "ref-\(UUID().uuidString)", directoryHint: .isDirectory)
        try BrahmaPaths.ensurePrivateDirectory(dir)
        return dir
    }

    // MARK: Text

    static func safe(_ s: String) -> String { SafeTitle.make(s).text }

    static func diffStat(_ diff: SafeGit.DiffText) -> String { diffStat(diff.stat) }

    /// `+A −R in N files` (binary files count as changed, with no lines).
    static func diffStat(_ files: [(path: String, added: Int?, removed: Int?)]) -> String {
        let added = files.reduce(0) { $0 + ($1.added ?? 0) }, removed = files.reduce(0) { $0 + ($1.removed ?? 0) }
        return "+\(added) \u{2212}\(removed) in \(files.count) \(files.count == 1 ? "file" : "files")"
    }

    static func lineCount(_ data: Data) -> Int {
        guard !data.isEmpty else { return 0 }
        let newlines = data.reduce(0) { $0 + ($1 == 0x0A ? 1 : 0) }
        return data.last == 0x0A ? newlines : newlines + 1
    }

    static func lines(_ n: Int) -> String { n == 1 ? "1 line" : "\(n) lines" }

    static let languages: [String: String] = [
        "swift": "Swift", "ts": "TypeScript", "tsx": "TypeScript", "js": "JavaScript", "jsx": "JavaScript", "mjs": "JavaScript",
        "cjs": "JavaScript", "py": "Python", "rb": "Ruby", "go": "Go", "rs": "Rust", "java": "Java", "kt": "Kotlin", "c": "C",
        "h": "C", "cc": "C++", "cpp": "C++", "hpp": "C++", "m": "Objective-C", "mm": "Objective-C++", "cs": "C#", "php": "PHP",
        "sh": "Shell", "bash": "Shell", "zsh": "Shell", "md": "Markdown", "json": "JSON", "yml": "YAML", "yaml": "YAML",
        "toml": "TOML", "html": "HTML", "css": "CSS", "scss": "SCSS", "sql": "SQL", "txt": "Text",
    ]

    /// The language a path's extension names, or "Text".
    static func language(of path: String) -> String {
        let name = PathBytes.components(path).last ?? path
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "Text" }
        return languages[name[name.index(after: dot)...].lowercased()] ?? "Text"
    }
}
