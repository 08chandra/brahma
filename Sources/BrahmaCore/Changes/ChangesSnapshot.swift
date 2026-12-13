import Foundation
import GRDB

/// Plan C Task C5b: the live changes engine's pinned numbers (global constraints, "Live changes").
public enum ChangesLimits {
    /// Recompute cadence while a stream is observed and the holder is running.
    public static let refreshInterval: Duration = .seconds(2)
    /// Recompute cadence while the holder isn't running.
    public static let idleInterval: Duration = .seconds(10)
    /// The app's FSEvents nudge debounce.
    public static let nudgeDebounce: Duration = .milliseconds(300)
    public static let maxPatchLines = 5000
    /// A changed file larger than this is summarized, its hunks not shown.
    public static let maxFileBytes = 2_097_152
    /// Hunk lines kept per file; the rest is "N more lines not shown".
    public static let maxFileHunkLines = 1500
    public static let maxFiles = 2000
    /// Final wave B6 (item 18, C7c C-1): the unchanged lines around each change in the owner's CHANGES patches (`-U<n>`), wider
    /// than git's 3 so a long unchanged run inside a hunk exists for the app to fold (`DiffModel.collapsed(context: 3)` folds a
    /// run over 6 lines). Every reading of the changes path (the live stream, the board, comments, a show's `at` hash) uses it,
    /// so one patch hash means one patch.
    public static let contextLines = 10
    /// B10 (Plan S Task S10, spec §8): the live diff's cadence follows its measured cost, `measured × 4`, at least
    /// `refreshInterval` (2 s) and at most `maxAdaptiveInterval` (10 s), so a large worktree's diff is not recomputed back to back.
    public static let maxAdaptiveInterval: Duration = .seconds(10)
    public static func adaptiveInterval(measured: Duration, floor: Duration = refreshInterval) -> Duration {
        max(floor, min(measured * 4, maxAdaptiveInterval))
    }
}

/// What a changes view compares (design: Codex-style live diffs). `main` is the live worktree against the merge base with
/// `main`; `head` against the item branch's last commit; `lastCheck` against the commit of the item's last check run;
/// `revisions` between two item revisions (`base`, `r<n>`, `head`, `worktree`).
public enum CompareMode: Hashable, Sendable, Codable {
    case main
    case head
    case lastCheck
    case revisions(from: String, to: String)

    /// The ref of this compare of item `key` (`ENG-1:diff@worktree`, `…?vs=head`, `…?vs=check`, `ENG-1:diff@r1..r2`).
    public func ref(key: String) -> WorkRef {
        switch self {
        case .main: return WorkRef(kind: .diff, id: key, branch: "worktree:\(key)")
        case .head: return WorkRef(kind: .diff, id: key, branch: "worktree:\(key)", params: ["vs": "head"])
        case .lastCheck: return WorkRef(kind: .diff, id: key, branch: "worktree:\(key)", params: ["vs": "check"])
        case .revisions(let from, let to):
            return WorkRef(kind: .diff, id: key, branch: to == "worktree" ? "worktree:\(key)" : nil, params: ["from": from, "to": to])
        }
    }

    /// The compare an item diff ref names; nil for a pinned snapshot or a ref that is no item diff. A committed `ENG-1:diff`
    /// is `base..head`.
    public init?(ref: WorkRef) {
        guard ref.kind == .diff, !ref.id.isEmpty, ref.params["snapshot"] == nil, ref.params["wt"] == nil else { return nil }
        if let from = ref.params["from"], let to = ref.params["to"] {
            self = .revisions(from: from, to: to)
        } else if ref.isWorktree {
            switch ref.params["vs"] {
            case nil: self = .main
            case "head"?: self = .head
            case "check"?: self = .lastCheck
            default: return nil
            }
        } else if ref.rev == nil {
            self = .revisions(from: "base", to: "head")
        } else {
            return nil
        }
    }

    /// Whether the target is the live worktree.
    public var isLive: Bool {
        switch self {
        case .main, .head, .lastCheck: return true
        case .revisions(_, let to): return to == "worktree"
        }
    }

    /// `base`, `r<n>`, `head` or `worktree` (a revision label the grammar accepts in that position).
    static func isFromLabel(_ s: String) -> Bool { s == "base" || isRunLabel(s) }
    static func isToLabel(_ s: String) -> Bool { s == "head" || s == "worktree" || isRunLabel(s) }
    static func isRunLabel(_ s: String) -> Bool { s.hasPrefix("r") && RefGrammar.number(String(s.dropFirst())) != nil }
}

public struct ChangedFile: Equatable, Sendable, Codable {
    public var path: String
    public var oldPath: String?
    /// `A`, `M`, `D` or `R`.
    public var status: String
    public var added: Int
    public var removed: Int
    /// `"binary · 1.2 MB → 1.3 MB"`, `"large file · 4.1 MB, diff not shown"` or `"1,500 more lines not shown"`.
    public var summary: String?
    /// C6b fix round 1 (I-1): the index of this file's section in `patch` (its `diff --git` block, in order), nil when the patch holds
    /// none (binary, large). The file's identity for a diff parser: `path` is the gated display form and need not equal the raw path.
    public var patchIndex: Int? = nil

    public init(path: String, oldPath: String? = nil, status: String, added: Int, removed: Int, summary: String? = nil, patchIndex: Int? = nil) {
        self.path = path; self.oldPath = oldPath; self.status = status; self.added = added; self.removed = removed; self.summary = summary
        self.patchIndex = patchIndex
    }
}

/// One computed view of an item's changes: redacted, capped and gated as the final display text (Rulings 53–56).
public struct ChangesSnapshot: Equatable, Sendable {
    public var key: String
    public var compare: CompareMode
    /// The base commit.
    public var base: String
    /// The target commit, or `"worktree"`.
    public var target: String
    public var files: [ChangedFile]
    public var added: Int
    public var removed: Int
    /// Redacted and capped.
    public var patch: String
    public var truncated: Bool
    public var tainted: Bool
    public var taintReason: String?
    /// The newest modification time among the changed files (live targets only; `SafeFS` fstat).
    public var lastEdit: Date?
    /// Changes when the shown patch or the file list changes.
    public var patchHash: String
    public var computedAt: Date
    /// Ruling C6b-2: the path of every `diff --git` section of `patch`, in order (`ChangesPatch.parse` over the shown patch). A diff
    /// parser's result must agree with it, section for section, before anything is drawn; `ChangedFile.patchIndex` indexes it.
    public var sectionPaths: [String] = []
    /// C6b R2-1: per section, per hunk, the engine's start lines and line counts (`DiffAnchoring.spans`: its own reading of the shown patch).
    /// A parser that reads any line differently disagrees with it, and the app refuses to render (`ChangesTabModel.verify`).
    public var sectionHunks: [[HunkSpan]] = []
}

/// C6b R2-1: one hunk's lines as the engine numbers them: `old` lines (context and removed), `new` lines (context and added) and
/// `shown` lines (every numbered line). The three fix the count of added, removed and context lines, so two readings that
/// classify any line differently never agree on all three. N3-1: `oldStart`/`newStart` are the numbers the hunk's first old and
/// new lines take (`DiffAnchoring.starts` of its header), so two readings that number a hunk from different lines never agree.
public struct HunkSpan: Equatable, Hashable, Sendable, CustomStringConvertible {
    public var oldStart: Int
    public var newStart: Int
    public var old: Int
    public var new: Int
    public var shown: Int

    public init(oldStart: Int, newStart: Int, old: Int, new: Int, shown: Int) {
        self.oldStart = oldStart; self.newStart = newStart; self.old = old; self.new = new; self.shown = shown
    }

    public var description: String { "(@\(oldStart),\(newStart) -\(old) +\(new) =\(shown))" }
}

/// A revision of an item: `base` (the merge base with `main`), `r<n>` (the commit of its n-th check run, oldest first),
/// `head` and `worktree`.
public struct ItemRevision: Equatable, Sendable {
    public var label: String
    public var sha: String?
    public var at: Date?
    public var checkStatus: String?
}

/// The patch before redaction, with the engine-derived facts the snapshot carries. Internal: `Store.changesRaw` makes it,
/// `Store.finishChanges` turns it into a `ChangesSnapshot` for one reader's known values.
struct RawChanges: Sendable {
    var key: String
    var compare: CompareMode
    var base: String
    var target: String
    var files: [ChangedFile]
    var patch: String
    var truncated: Bool
    var tainted: Bool
    var taintReason: String?
    var lastEdit: Date?
}

extension Store {
    /// The changes of item `key` for `reader`: the access check first (the live worktree rule, `RefAccess`; the generic text
    /// on refusal), bases only from engine records, then the patch redacted (`RedactedCopy`: secret patterns and every form
    /// of every stored value) and gated as the final text. Nothing is stored.
    public func changesSnapshot(companyId: String, key: String, compare: CompareMode, reader: Reader,
                                knownValues: [(name: String, value: String)], now: Date) throws -> ChangesSnapshot {
        try checkChangesAccess(companyId: companyId, key: key, compare: compare, reader: reader)
        let raw = try changesRaw(companyId: companyId, key: key, compare: compare, caller: reader)
        return Self.finishChanges(raw, knownValues: knownValues, now: now)
    }

    /// `WorkError.notFound(refUnavailable)` unless `reader` may read the compare's ref in full.
    func checkChangesAccess(companyId: String, key: String, compare: CompareMode, reader: Reader) throws {
        let ref = compare.ref(key: key)
        let decision = try writer.read { db in try RefAccess.canRead(reader, ref, companyId: companyId, db: db, catalog: catalog) }
        guard case .allowed = decision else { throw WorkError.notFound(Self.refUnavailable) }
    }

    /// The item's revisions: `base`, `r1`…`r<n>`, `head`, `worktree`.
    public func itemRevisions(companyId: String, key: String) throws -> [ItemRevision] {
        guard let company = try company(id: companyId),
              let item = try writer.read({ db in try RefAccess.item(db, companyId, key) }) else { throw WorkError.notFound(Self.refUnavailable) }
        let git = try refGit(URL(fileURLWithPath: company.workspacePath, isDirectory: true))
        let runs = try checkRuns(companyId: companyId, itemId: item.id)
        let head = try git.head("item/\(item.key)")
        let base = try git.mergeBase("main", head)
        var out = [ItemRevision(label: "base", sha: base, at: nil, checkStatus: nil)]
        for (i, run) in runs.enumerated() {
            out.append(ItemRevision(label: "r\(i + 1)", sha: run.commit, at: run.createdAt, checkStatus: run.status.rawValue))
        }
        out.append(ItemRevision(label: "head", sha: head, at: nil, checkStatus: nil))
        out.append(ItemRevision(label: "worktree", sha: nil, at: nil, checkStatus: nil))
        return out
    }

    /// The item's check runs, oldest first (engine records: `verificationRun`).
    func checkRuns(companyId: String, itemId: String) throws -> [VerificationRun] {
        try writer.read { db in
            try VerificationRun.fetchAll(db, sql: """
                SELECT * FROM verificationRun WHERE companyId = ? AND itemId = ? ORDER BY createdAt ASC, rowid ASC
                """, arguments: [companyId, itemId])
        }
    }

    /// The base commit and the target (`nil`: the live worktree) of a compare, from engine records only: the merge base with
    /// `main`, `head(item/<KEY>)`, the runs' commits. `Outcome`-free: throws `WorkError.notFound` for a revision that isn't.
    func changesBases(companyId: String, item: WorkItem, compare: CompareMode, git: SafeGit) throws -> (base: String, target: String?) {
        let head = try git.head("item/\(item.key)")
        func run(_ label: String) throws -> String {
            let runs = try checkRuns(companyId: companyId, itemId: item.id)
            guard label.hasPrefix("r"), let n = Int(label.dropFirst()), n >= 1, n <= runs.count else {
                throw WorkError.notFound("\(item.key) has no revision \(Store.flat(label, max: 20))")
            }
            try SafeGit.checkRevShape(runs[n - 1].commit)
            return runs[n - 1].commit
        }
        func revision(_ label: String) throws -> String? {
            switch label {
            case "base": return try git.mergeBase("main", head)
            case "head": return head
            case "worktree": return nil
            default: return try run(label)
            }
        }
        switch compare {
        case .main: return (try git.mergeBase("main", head), nil)
        case .head: return (head, nil)
        case .lastCheck:
            guard let last = try checkRuns(companyId: companyId, itemId: item.id).last else { throw WorkError.notFound("\(item.key) has no check run yet") }
            try SafeGit.checkRevShape(last.commit)
            return (last.commit, nil)
        case .revisions(let from, let to):
            guard CompareMode.isFromLabel(from), CompareMode.isToLabel(to) else { throw WorkError.notFound(Self.refUnavailable) }
            guard let base = try revision(from) else { throw WorkError.notFound(Self.refUnavailable) }
            return (base, try revision(to))
        }
    }

    /// The unredacted changes of `key` (no access check: callers check first). Live targets go through
    /// `SafeGit.worktreeDiff` on a temp index (the agent's own `.git`/index is never read or written); committed pairs
    /// through `SafeGit.diff`. Binary and over-cap files get a summary and no hunks; a file's hunks are cut at
    /// `ChangesLimits.maxFileHunkLines`.
    /// `caller`: who the raw changes are for (Ruling S10-R3: an unheld item's live diff is the owner's alone).
    func changesRaw(companyId: String, key: String, compare: CompareMode, caller: Reader) throws -> RawChanges {
        guard let company = try company(id: companyId),
              let item = try writer.read({ db in try RefAccess.item(db, companyId, key) }) else { throw WorkError.notFound(Self.refUnavailable) }
        let workspace = URL(fileURLWithPath: company.workspacePath, isDirectory: true)
        let git = try refGit(workspace)
        let (base, target) = try changesBases(companyId: companyId, item: item, compare: compare, git: git)
        let ref = compare.ref(key: item.key)
        let taint = try refTaint(ref, companyId: companyId)
        var files: [ChangedFile] = []
        var patch = "", truncated = false
        var lastEdit: Date?
        var sizes: [String: Int] = [:]
        do {
            if let target {
                let diff = try git.diff(base: base, head: target, path: nil, patchSkipOver: ChangesLimits.maxFileBytes,
                                        context: ChangesLimits.contextLines)
                let parsed = ChangesPatch.parse(diff.patch)
                truncated = diff.truncated
                var stat = diff.stat
                if stat.count > ChangesLimits.maxFiles { stat = Array(stat.prefix(ChangesLimits.maxFiles)); truncated = true }
                let statuses = Dictionary(parsed.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
                let skipped = Set(diff.skipped)
                for s in stat {
                    let section = statuses[s.path]
                    let large = skipped.contains(s.path)
                    let binary = !large && (s.added == nil || section?.binary == true)
                    files.append(ChangedFile(path: s.path, oldPath: nil, status: section?.status ?? (large && s.removed == 0 ? "A" : "M"),
                                             added: s.added ?? 0, removed: s.removed ?? 0, summary: large ? "large" : binary ? "binary" : nil))
                    if large || binary {
                        sizes[s.path] = (try? git.blobSize(rev: target, path: s.path)) ?? 0
                    }
                }
                (patch, files, truncated) = Self.assemble(parsed, files: files, truncated: truncated, bytes: sizes,
                                                           oldSize: { path in try? git.blobSize(rev: base, path: path) })
            } else {
                // Plan S Task S10: the diff is the helper's (its sizes and times are `lstat`s in the helper).
                let diff = try worktreeDiffBlocking(companyId: item.companyId, key: item.key, against: base,
                                                    patchSkipOver: ChangesLimits.maxFileBytes, context: ChangesLimits.contextLines,
                                                    caller: caller)
                let parsed = ChangesPatch.parse(diff.patch)
                let binaryByParse = Set(parsed.filter(\.binary).map(\.path))
                let skipped = Set(diff.skipped)
                for f in diff.files {
                    let large = skipped.contains(f.path)
                    let binary = !large && ((f.added == nil && f.status != "D") || binaryByParse.contains(f.path))
                    files.append(ChangedFile(path: f.path, oldPath: nil, status: f.status == "T" ? "M" : f.status, added: f.added ?? 0,
                                             removed: f.removed ?? 0, summary: large ? "large" : binary ? "binary" : nil))
                    sizes[f.path] = f.bytes
                }
                (patch, files, truncated) = Self.assemble(parsed, files: files, truncated: diff.truncated, bytes: sizes,
                                                           oldSize: { path in try? git.blobSize(rev: base, path: path) })
                // The newest edit among the changed files that are present (their times from the helper's `lstat`).
                for f in diff.files where f.status != "D" {
                    guard let mtime = f.mtime else { continue }
                    if lastEdit.map({ mtime > $0 }) ?? true { lastEdit = mtime }
                }
            }
        } catch let e as WorkError {
            throw e
        } catch {
            // A missing worktree, a refused walk, a git failure: the ref isn't available (no agent-controlled text).
            throw WorkError.notFound(Self.refUnavailable)
        }
        return RawChanges(key: item.key, compare: compare, base: base, target: target ?? "worktree", files: files, patch: patch,
                          truncated: truncated, tainted: taint.tainted, taintReason: taint.reason, lastEdit: lastEdit)
    }

    /// The patch of the kept sections, each file's hunks cut at the per-file cap, binary and over-cap files dropped with a
    /// summary. `truncated` is cleared when git's cut fell inside a section that is not shown anyway.
    static func assemble(_ sections: [ChangesPatch.Section], files: [ChangedFile], truncated: Bool, bytes: [String: Int],
                         oldSize: (String) -> Int?) -> (patch: String, files: [ChangedFile], truncated: Bool) {
        var byPath = Dictionary(sections.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [String] = []
        var files = files
        var truncated = truncated
        let lastSection = sections.last?.path
        var emitted = 0
        for i in files.indices {
            let path = files[i].path
            let section = byPath.removeValue(forKey: path)
            let size = bytes[path] ?? 0
            files[i].patchIndex = nil
            if files[i].summary == "binary" {
                let old = oldSize(path) ?? 0
                files[i].summary = "binary · \(ChangesFormat.bytes(old)) → \(ChangesFormat.bytes(size))"
                files[i].added = 0; files[i].removed = 0
                if lastSection == path { truncated = false }
                continue
            }
            if files[i].summary == "large" || size > ChangesLimits.maxFileBytes {
                let shown = size > 0 ? size : (oldSize(path) ?? 0)
                files[i].summary = "large file · \(ChangesFormat.bytes(shown)), diff not shown"
                if lastSection == path { truncated = false }
                continue
            }
            guard let section else { continue }
            files[i].patchIndex = emitted
            emitted += 1
            out.append(contentsOf: section.header)
            // Hunk lines (not `@@` headers) count towards the per-file cap; the rest is summarized.
            var content = 0, dropped = 0
            for line in section.hunks {
                let header = ChangesPatch.marker(line) == .hunkHeader
                if content >= ChangesLimits.maxFileHunkLines { if !header { dropped += 1 }; continue }
                out.append(line)
                if !header { content += 1 }
            }
            if dropped > 0 { files[i].summary = "\(ChangesFormat.count(dropped)) more lines not shown" }
        }
        if out.count > ChangesLimits.maxPatchLines { out = Array(out.prefix(ChangesLimits.maxPatchLines)); truncated = true }
        var patch = out.joined(separator: "\n")
        if !patch.isEmpty { patch += "\n" }
        return (patch, files, truncated)
    }

    /// The snapshot for one reader's known values: the patch redacted (`RedactedCopy.make`: every secret pattern and every
    /// form of every stored value), then gated as the final text (`TextGate.holdsSecret`: a patch the redaction did not
    /// clear is withheld whole, never cut around a value); each path and summary gated the same way. Nothing changes a
    /// field after its gate. `patchHash` covers the shown patch and the file list.
    static func finishChanges(_ raw: RawChanges, knownValues: [(name: String, value: String)], now: Date) -> ChangesSnapshot {
        let gate = GlobalSearch.TextGate(knownValues: knownValues)
        var patch = String(decoding: RedactedCopy.make(Data(raw.patch.utf8), findings: [], knownValues: knownValues), as: UTF8.self)
        if gate.holdsSecret(patch) { patch = Self.withheldPatch }
        var files: [ChangedFile] = []
        for var f in raw.files {
            f.path = gate.final(f.path, max: 512) ?? Self.withheldPath
            if let old = f.oldPath { f.oldPath = gate.final(old, max: 512) ?? Self.withheldPath }
            if let s = f.summary { f.summary = gate.final(s, max: 200) ?? "withheld" }
            files.append(f)
        }
        let listing = files.map { "\($0.status) \($0.path) \($0.oldPath ?? "") +\($0.added) -\($0.removed) \($0.summary ?? "")" }.joined(separator: "\n")
        let hash = SHA256.hex(Data((patch + "\u{0}" + listing + "\u{0}" + raw.base + "\u{0}" + raw.target).utf8))
        // C6b-2: the sections as the shown (redacted) patch has them; a withheld patch has none.
        let sections = patch == Self.withheldPatch ? [] : ChangesPatch.parse(patch)
        let sectionPaths = sections.map(\.path)
        // R2-1: and their hunks' line counts, by the engine's one classification rule.
        let sectionHunks = sections.map(DiffAnchoring.spans(of:))
        return ChangesSnapshot(key: raw.key, compare: raw.compare, base: raw.base, target: raw.target, files: files,
                               added: files.reduce(0) { $0 + $1.added }, removed: files.reduce(0) { $0 + $1.removed }, patch: patch,
                               truncated: raw.truncated, tainted: raw.tainted, taintReason: raw.taintReason, lastEdit: raw.lastEdit,
                               patchHash: hash, computedAt: now, sectionPaths: sectionPaths, sectionHunks: sectionHunks)
    }

    static let withheldPatch = "[patch withheld: it still looks like it holds a stored secret after redaction]\n"
    static let withheldPath = "[path withheld]"
}

/// Plain parsing of a unified patch into per-file sections (no regex over agent text). The path helpers are public so the app's
/// `DiffModel` reads paths exactly as the engine does (C6b I-1).
public enum ChangesPatch {
    /// C7a fix round 1 (I-1): the engine's identity of any patch — each section's path and the start lines and counts of its
    /// hunks, read exactly as `ChangesSnapshot.sectionPaths`/`sectionHunks` are — so a static diff or a commit can be verified
    /// against it (`ChangesTabModel.verify`) before anything of the app's parse is drawn.
    public static func identity(_ patch: String) -> (paths: [String], hunks: [[HunkSpan]]) {
        let sections = parse(patch)
        return (sections.map(\.path), sections.map(DiffAnchoring.spans(of:)))
    }

    /// C6b R2-1: what a patch line is to a hunk reader.
    public enum LineMarker: Equatable, Sendable {
        /// `@@ … @@`.
        case hunkHeader
        /// `+`, `-`, ` `.
        case add, del, context
        /// `\ No newline at end of file`.
        case note
        /// Anything else (an empty line, a line no hunk reader numbers).
        case other
    }

    /// C6b R2-1: the ONE classification rule for every unified-diff line, the engine's and the app's `DiffModel`: the FIRST UNICODE
    /// SCALAR (then the second, for `@@`). Never a `Character`: `"+\u{301}x".hasPrefix("+")` is false because the combining mark
    /// joins the `+` into one grapheme, so a Character reading turns an agent-written added line into context and shifts every
    /// later number of its hunk.
    public static func marker(_ line: String) -> LineMarker {
        var scalars = line.unicodeScalars.makeIterator()
        guard let first = scalars.next() else { return .other }
        switch first {
        case "@": return scalars.next() == "@" ? .hunkHeader : .other
        case "+": return .add
        case "-": return .del
        case " ": return .context
        case "\\": return .note
        default: return .other
        }
    }

    struct Section {
        var path: String
        /// `A`, `M`, `D` or `R`.
        var status: String
        var binary: Bool
        /// The lines before the first hunk (`diff --git …`, modes, `index`, `---`, `+++`).
        var header: [String]
        /// The lines from the first `@@` on.
        var hunks: [String]
    }

    static func parse(_ patch: String) -> [Section] {
        var sections: [Section] = []
        var current: Section?
        var inHunks = false
        func close() { if let s = current { sections.append(s) }; current = nil; inHunks = false }
        for line in lines(patch) {
            if line.hasPrefix("diff --git ") {
                close()
                current = Section(path: Self.pathFromGitLine(line), status: "M", binary: false, header: [line], hunks: [])
                continue
            }
            guard var s = current else { continue }
            if !inHunks {
                if marker(line) == .hunkHeader {
                    inHunks = true
                    s.hunks.append(line)
                } else {
                    applyHeaderLine(line, path: &s.path, status: &s.status, binary: &s.binary)
                    s.header.append(line)
                }
            } else {
                s.hunks.append(line)
            }
            current = s
        }
        close()
        // The split leaves one empty trailing line after the final newline.
        for i in sections.indices where sections[i].hunks.last == "" { sections[i].hunks.removeLast() }
        for i in sections.indices where sections[i].hunks.isEmpty && sections[i].header.last == "" { sections[i].header.removeLast() }
        return sections
    }

    /// Final wave B3 (item 16, the parser-differential class): the ONE reading of a section's header line (a line between `diff
    /// --git` and the first `@@`), the engine's and the app's `DiffModel`: how it changes the section's status, path and binary
    /// flag. `new file mode` → A; `deleted file mode` → D; `rename from`/`rename to` → R; `Binary files …`/`GIT binary patch` →
    /// binary; `rename to <p>` and `+++ b/<p>` name the path (a pure rename — `similarity index 100%` — has no `---`/`+++`
    /// lines, so `rename to` is what names it); for a deleted file (`+++ /dev/null`) `--- a/<p>` names it — a path holding ` b/`
    /// is settled only by these, never by the `diff --git` line's two halves.
    public static func applyHeaderLine(_ line: String, path: inout String, status: inout String, binary: inout Bool) {
        if line.hasPrefix("new file mode") { status = "A" }
        else if line.hasPrefix("deleted file mode") { status = "D" }
        else if line.hasPrefix("rename from") { status = "R" }
        else if line.hasPrefix("rename to ") {
            status = "R"
            let name = String(line.dropFirst("rename to ".count))
            path = prefixedPath(name, "") ?? name
        }
        else if line.hasPrefix("Binary files ") || line == "GIT binary patch" { binary = true }
        else if line.hasPrefix("+++ "), let p = prefixedPath(String(line.dropFirst(4)), "b/") { path = p }
        else if line.hasPrefix("--- "), status == "D", let p = prefixedPath(String(line.dropFirst(4)), "a/") { path = p }
    }

    /// Final wave B3 (item 16): the ONE text rule for a hunk body line, the engine's (`DiffAnchoring`: relocation hashes, the
    /// holder's quote) and the app's (`DiffLine.text`): the first scalar (its `+`/`-`/space marker) dropped, then one trailing CR
    /// removed — the line ending of a CRLF file, which `DiffLine.endsWithCR` keeps for the view's marker. Nothing else changes.
    public static func lineText(_ line: String) -> String {
        var text = String(line.unicodeScalars.dropFirst())
        if text.unicodeScalars.last == "\r" { text.unicodeScalars.removeLast() }
        return text
    }

    /// Ruling C6b-2: the one line-boundary rule both the engine and the app's `DiffModel` use — split on U+000A by scalar (a `\r\n`
    /// is one `Character`, so `split(separator:)` on a String would glue a CRLF line to the next file's `diff --git` and shift every
    /// later section). Every other scalar, a trailing U+000D included, stays in the line: it is content the patch carries (the app's
    /// parser shows one trailing CR as the line ending; `DiffAnchoring` hashes the shown form). A trailing newline yields a last
    /// empty line.
    public static func lines(_ text: String) -> [String] {
        var out: [String] = []
        var current = String.UnicodeScalarView()
        for s in text.unicodeScalars {
            if s == "\n" {
                out.append(String(current))
                current = String.UnicodeScalarView()
            } else {
                current.append(s)
            }
        }
        out.append(String(current))
        return out
    }

    /// `diff --git a/<p> b/<p>` → `<p>` (the two halves agree without renames; a path holding ` b/` is settled by `+++`). A
    /// path git quotes (`"a/…"`, C escapes) is unquoted.
    public static func pathFromGitLine(_ line: String) -> String {
        let rest = String(line.dropFirst("diff --git ".count))
        if rest.hasPrefix("\"") {
            // `"a/<p>" "b/<p>"`: the first quoted string.
            var end = rest.index(after: rest.startIndex)
            while end < rest.endIndex, rest[end] != "\"" { end = rest[end] == "\\" ? rest.index(end, offsetBy: 2, limitedBy: rest.endIndex) ?? rest.endIndex : rest.index(after: end) }
            guard end < rest.endIndex, let p = prefixedPath(String(rest[...end]), "a/") else { return rest }
            return p
        }
        guard rest.hasPrefix("a/") else { return rest }
        // The path appears twice: `<p> b/<p>`; take the longest prefix that repeats.
        let text = String(rest.dropFirst(2))
        if let range = text.range(of: " b/") {
            let first = String(text[..<range.lowerBound]), second = String(text[range.upperBound...])
            if first == second { return first }
        }
        return text
    }

    /// `<prefix><path>` or `"<prefix><path>"` (git's C-style quoting: `\\`, `\"`, `\n`, `\t`, `\ooo`…) → the path; nil for anything else.
    public static func prefixedPath(_ s: String, _ prefix: String) -> String? {
        var text = s
        // git ends a `---`/`+++` name that holds a space with a tab (for `patch`).
        if text.hasSuffix("\t") { text.removeLast() }
        if text.hasPrefix("\""), text.hasSuffix("\""), text.count >= 2 {
            guard let unquoted = unquote(String(text.dropFirst().dropLast())) else { return nil }
            text = unquoted
        }
        guard text.hasPrefix(prefix) else { return nil }
        return String(text.dropFirst(prefix.count))
    }

    /// The bytes of a C-quoted git path, decoded as UTF-8; nil for a malformed escape.
    public static func unquote(_ s: String) -> String? {
        var bytes: [UInt8] = []
        var it = Array(s.utf8)[...]
        while let b = it.first {
            it = it.dropFirst()
            guard b == UInt8(ascii: "\\") else { bytes.append(b); continue }
            guard let e = it.first else { return nil }
            it = it.dropFirst()
            switch e {
            case UInt8(ascii: "n"): bytes.append(0x0A)
            case UInt8(ascii: "t"): bytes.append(0x09)
            case UInt8(ascii: "r"): bytes.append(0x0D)
            case UInt8(ascii: "a"): bytes.append(0x07)
            case UInt8(ascii: "b"): bytes.append(0x08)
            case UInt8(ascii: "f"): bytes.append(0x0C)
            case UInt8(ascii: "v"): bytes.append(0x0B)
            case UInt8(ascii: "\\"), UInt8(ascii: "\""): bytes.append(e)
            case 0x30...0x37:
                var value = Int(e - 0x30)
                var digits = 1
                while digits < 3, let d = it.first, (0x30...0x37).contains(d) { value = value * 8 + Int(d - 0x30); it = it.dropFirst(); digits += 1 }
                guard value <= 255 else { return nil }
                bytes.append(UInt8(value))
            default: return nil
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// Display formatting for the changes views.
enum ChangesFormat {
    /// `512 B`, `1.2 KB`, `4.1 MB` (decimal units, one decimal).
    static func bytes(_ n: Int) -> String {
        if n < 1000 { return "\(n) B" }
        if n < 1_000_000 { return String(format: "%.1f KB", Double(n) / 1000) }
        return String(format: "%.1f MB", Double(n) / 1_000_000)
    }

    /// `1,500`.
    static func count(_ n: Int) -> String {
        let digits = Array(String(n))
        var out = ""
        for (i, d) in digits.enumerated() {
            if i > 0, (digits.count - i) % 3 == 0 { out.append(",") }
            out.append(d)
        }
        return out
    }
}
