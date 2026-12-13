import Foundation
import GRDB
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import BrahmaSafety

/// `close(2)` (inside `Store`, `close` names the store's own method).
private func closeFD(_ fd: Int32) { _ = close(fd) }

extension MemorySource {
    /// Plan 4a's memory source: published artifacts, cited as `AR-<n>` (ML's list is open to later plans).
    public static let artifact = MemorySource(rawValue: "artifact")
}

/// The texts `publishArtifact`, `deleteArtifact` and `brahma artifacts` refuse with.
public enum ArtifactMessages {
    public static let outsideWorkspace = "artifacts must be inside your company workspace"
    public static let engineFolder = "that folder can't be published"
    public static let notRegular = "only regular files can be published"
    public static let archive = "this archive expands too much to preview safely"
    public static let fileCap = "artifact files are limited to 50 MB"
    public static let videoCap = "videos are limited to 500 MB"
    public static let folderCap = "folders are limited to 500 files and 200 MB"
    public static let rate = "you can publish \(ArtifactPolicy.publishesPerHour) artifacts per hour"
    public static let playlist = "streaming playlists can't be published; publish the video file"
    public static let needsIndex = "a folder needs index.html"
    public static let folderSymlink = "folders with symlinks can't be published"
    public static let moved = "the file moved while it was being published; publish it again"
    public static let notYourRole = "publish_artifact is not available to your role"
    public static let ownerDeletes = "only the owner can delete artifacts"
    public static let refShape = "artifact keys look like AR-<n>"
    public static let largeGLTF = "a .gltf over 20 MB can't be published; publish a .glb"
    public static let emptyTitle = "the title is empty"
    public static let longTitle = "the title is longer than \(ArtifactPolicy.titleMax) characters"

    /// `"this company's artifacts use <n> GB of 2 GB; delete old ones first"`, `<n>` to one decimal.
    public static func quota(usedBytes: Int64) -> String {
        let gb = Double(1 << 30)
        let used = String(format: "%.1f", Double(usedBytes) / gb)
        return "this company's artifacts use \(used) GB of \(ArtifactPolicy.companyQuotaBytes / (1 << 30)) GB; delete old ones first"
    }

    public static func unsupportedGLTF(_ uri: String) -> String { "unsupported glTF resource \(ReviewDigest.flat(uri, max: 100))" }

    static func unsupported(ext: String) -> String {
        ext.isEmpty ? "files without an extension can't be published" : ".\(ReviewDigest.flat(ext, max: 20)) files can't be published"
    }

    static func missing(_ path: String) -> String { "nothing to publish at \(ReviewDigest.flat(path, max: 200))" }
}

/// Test seams of `Store.publishArtifact`: right after the source was resolved (before the helper is called).
struct ArtifactPublishHooks {
    var afterResolve: (() -> Void)?
    /// Plan S Task S11: given the staged copy's digest (`StagedArtifactDigest`; nil when it could not be read), an artifact
    /// already published for the same request in this turn, which is returned instead (the staged copy goes, nothing is
    /// recorded). The engine's per-turn dedupe.
    var existing: ((String?) throws -> Artifact?)?

    init(afterResolve: (() -> Void)? = nil) {
        self.afterResolve = afterResolve
    }
}

extension Store {
    /// Directory entries the staged copy's digest visits, and how deep it goes (`StagedArtifactDigest`).
    static let artifactWalkEntries = 10_000
    static let artifactWalkDepth = 32
    /// The most of a .gltf the helper reads to find its siblings (the app's in-process glTF cap, `RendererCaps`).
    static let maxGLTFJSONBytes = StageCopyOp.maxGLTFJSONBytes

    // MARK: Publish

    /// Copies a workspace file or folder to `.brahma/artifacts/<number>-<slug(title)>/` and records it as `AR-<number>`.
    ///
    /// - Who: the owner, or an agent of this company whose role has `publish_artifact` (`not in your company` otherwise), at
    ///   most `ArtifactPolicy.publishesPerHour` per agent per rolling hour. `itemKey` must name an item of this company.
    /// - Where: `sourcePath` (relative to `baseDirectory`) is resolved with `realpath`, and must lie inside the resolved
    ///   workspace, outside `.git` and outside `.brahma/` except the caller's own leased worktree. The source is then a
    ///   verified `Place` (a file, a folder, or a .gltf's folder) inside the publisher's helper reach.
    /// - How (Plan S Task S11): the helper's `stageCopy` makes the copy under its call dir with 4a's rules (no link followed,
    ///   regular single-link files, the per-kind and folder caps and the quota counted while copying, the sniff, the zip
    ///   ratio, `index.html`, glTF bare-name siblings). The engine never opens the agent's file for its bytes: it re-checks
    ///   the quiescent copy (`recheckStaged`: names, kinds, caps, regular, one link, size and SHA-256 as listed, the first
    ///   bytes against each extension) as it streams it into a fresh staging folder of its artifacts folder.
    /// - Then, in one transaction: the rate and the company quota, the number, the copy moved into place, the row, its
    ///   memory doc (`MemorySource.artifact`, company access) and the activity line. Any refusal leaves nothing behind.
    public func publishArtifact(companyId: String, by sender: Sender, sourcePath: String, title: String, itemKey: String?,
                                baseDirectory: URL, now: Date = Store.now()) throws -> Artifact {
        try publishArtifact(companyId: companyId, by: sender, sourcePath: sourcePath, title: title, itemKey: itemKey,
                            baseDirectory: baseDirectory, now: now, hooks: ArtifactPublishHooks())
    }

    func publishArtifact(companyId: String, by sender: Sender, sourcePath: String, title: String, itemKey: String?,
                         baseDirectory: URL, now: Date, hooks: ArtifactPublishHooks) throws -> Artifact {
        let cleanTitle = try redact(try Self.artifactTitle(title))

        // Who, for which item, and the caller's own worktree.
        struct Caller {
            var company: Company; var id: String; var handle: String; var isAgent: Bool; var worktreeKey: String?; var itemId: String?
            /// Why the publishing session counts as tainted (ML's rule for agent-written text; `Store.currentTaint`), or nil.
            var taint: String?
        }
        let caller: Caller = try writer.read { db in
            guard let company = try Company.fetchOne(db, key: companyId) else { throw WorkError.notFound("no such company") }
            var c = Caller(company: company, id: "owner", handle: "owner", isAgent: false, worktreeKey: nil, itemId: nil, taint: nil)
            switch sender {
            case .owner: break
            case .system, .ownerClient: throw WorkError.forbidden("only the owner or an agent can publish artifacts")
            case .agent(let id):
                let actor = try resolveActor(db, sender, companyId: companyId)
                guard let agent = try Agent.fetchOne(db, key: id),
                      catalog.template(role: agent.role, pack: company.packId).companyTools.contains("publish_artifact") else {
                    throw WorkError.forbidden(ArtifactMessages.notYourRole)
                }
                c.id = id; c.handle = actor.handle; c.isAgent = true
                // As every other writer counts it: a turn's mark, the agent row, or the hook-error flag file under the data
                // home (`currentTaint`; an unreadable flag reads as tainted).
                c.taint = try Self.taintAt(db: db, agentId: id, at: now) ?? Self.currentTaint(db: db, agentId: id, home: dataHome)
                try Self.checkArtifactRate(db, companyId: companyId, publisherId: id, now: now)
                if let lease = try WorkLease.filter(Column("agentId") == id && Column("companyId") == companyId).fetchOne(db) {
                    c.worktreeKey = try String.fetchOne(db, sql: "SELECT key FROM workItem WHERE id = ? AND companyId = ?",
                                                        arguments: [lease.itemId, companyId])
                }
            }
            if let raw = itemKey?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                guard let item = try WorkItem.filter(Column("companyId") == companyId && Column("key") == raw.uppercased()).fetchOne(db) else {
                    throw WorkError.notFound("no such work item")
                }
                c.itemId = item.id
            }
            return c
        }

        // Where: resolved and confined, then the source a verified place of the publisher's reach.
        let workspace = URL(fileURLWithPath: caller.company.workspacePath, isDirectory: true)
        let source = try Self.resolveArtifactSource(sourcePath, base: baseDirectory, workspace: workspace,
                                                    ownWorktreeKey: caller.worktreeKey)
        hooks.afterResolve?()
        // The quota, before anything is copied (the helper counts each file against what is left; checked again, with the
        // bytes copied, when the artifact is recorded).
        let usedBefore = try artifactBytes(companyId: companyId)
        if usedBefore >= ArtifactPolicy.companyQuotaBytes { throw WorkError.conflict(ArtifactMessages.quota(usedBytes: usedBefore)) }
        let call = try stageCall(source: source, shown: sourcePath, companyId: companyId,
                                 agent: caller.isAgent ? (caller.id, caller.worktreeKey) : nil,
                                 neutralName: caller.taint != nil, remaining: ArtifactPolicy.companyQuotaBytes - usedBefore)
        let reply: HelperReply<StageCopyResult>
        do throws(HelperError) {
            reply = try helper.runBlocking(.stageCopy, args: call.args, principals: call.principals, places: call.places, network: .none)
        } catch {
            throw Self.stageError(error, shown: sourcePath, usedBefore: usedBefore)
        }
        defer { reply.finish() }

        // The copy, re-checked as it is streamed into a fresh staging folder of the engine's artifacts folder.
        let staging = try ArtifactStaging.make(workspace: workspace)
        defer { staging.closeAll() }
        var placed: String?
        do {
            let copied = try Self.recheckStaged(reply, args: call.args, into: staging.fd)
            if let existing = hooks.existing, let earlier = try existing(StagedArtifactDigest.of(directory: staging.fd)) {
                try staging.remove(staging.name)
                return earlier
            }
            // A tainted session's words name nothing an agent's prompt shows (the digest's path).
            let slug = caller.taint != nil ? "artifact" : String(Store.slug(for: cleanTitle).prefix(60))
            return try writer.write { db in
                if caller.isAgent { try Self.checkArtifactRate(db, companyId: companyId, publisherId: caller.id, now: now) }
                let used = try Int64.fetchOne(db, sql: "SELECT COALESCE(SUM(bytes), 0) FROM artifact WHERE companyId = ?",
                                              arguments: [companyId]) ?? 0
                if used + copied.bytes > ArtifactPolicy.companyQuotaBytes {
                    throw WorkError.conflict(ArtifactMessages.quota(usedBytes: used))
                }
                let number = try Self.nextArtifactNumber(db, companyId: companyId)
                let folder = "\(number)-\(slug.isEmpty ? "artifact" : slug)"
                try staging.place(as: folder)
                placed = folder
                let artifact = Artifact(id: UUID().uuidString, companyId: companyId, number: number, title: cleanTitle, kind: copied.kind,
                                        storedPath: ".brahma/artifacts/\(folder)", entryFile: copied.entryFile,
                                        sourcePath: source.resolved, publishedById: caller.id, itemId: caller.itemId,
                                        bytes: copied.bytes, createdAt: now, tainted: caller.taint != nil,
                                        taintReason: caller.taint.map { "written by a session that read \($0)" })
                try artifact.insert(db)
                try ingest(db: db, MemoryIngestDoc(
                    companyId: companyId, source: .artifact, sourceId: artifact.id, ref: artifact.ref, title: artifact.title,
                    body: "\(artifact.kind.rawValue) artifact: \(artifact.title)", access: .company, readerSet: nil,
                    futureHolders: false, sensitivity: .normal, provenance: artifact.provenance,
                    tainted: artifact.tainted, taintReason: artifact.taintReason,
                    authorId: artifact.publishedById,
                    itemId: artifact.itemId, createdAt: now), now: now)
                try ActivityEvent(companyId: companyId, agentId: caller.isAgent ? caller.id : nil, turnId: nil, kind: .preview,
                                  text: "\(artifact.ref) published by @\(caller.handle): \(ReviewDigest.flat(artifact.title, max: 200))",
                                  createdAt: now).insert(db)
                return artifact
            }
        } catch {
            if let placed { try? staging.remove(placed) }
            try? staging.remove(staging.name)
            throw error
        }
    }

    // MARK: Read and delete

    /// The company's artifacts, newest first.
    public func artifacts(companyId: String, limit: Int = 20) throws -> [Artifact] {
        try writer.read { db in
            try Artifact.filter(Column("companyId") == companyId).order(Column("number").desc).limit(max(0, limit)).fetchAll(db)
        }
    }

    public func latestArtifact(companyId: String) throws -> Artifact? { try artifacts(companyId: companyId, limit: 1).first }

    public func artifact(companyId: String, number: Int) throws -> Artifact? {
        try writer.read { db in
            try Artifact.filter(Column("companyId") == companyId && Column("number") == number).fetchOne(db)
        }
    }

    /// Bytes the company's artifacts hold (the quota counts these).
    public func artifactBytes(companyId: String) throws -> Int64 {
        try writer.read { db in
            try Int64.fetchOne(db, sql: "SELECT COALESCE(SUM(bytes), 0) FROM artifact WHERE companyId = ?", arguments: [companyId]) ?? 0
        }
    }

    /// Deletes an artifact (owner only): its row, its memory doc (`removeMemoryDoc`) and its copy, which is removed by
    /// descriptor, never through a link.
    public func deleteArtifact(id: String, by sender: Sender, now: Date = Store.now()) throws {
        try ProcessRole.refuseInAgentProcess()  // final wave B3 (item 28)
        guard case .owner = sender else { throw WorkError.forbidden(ArtifactMessages.ownerDeletes) }
        let artifact: Artifact = try writer.write { db in
            guard let a = try Artifact.fetchOne(db, key: id) else { throw WorkError.notFound("no such artifact") }
            try a.delete(db)
            try ActivityEvent(companyId: a.companyId, agentId: nil, turnId: nil, kind: .preview,
                              text: "\(a.ref) deleted by the owner", createdAt: now).insert(db)
            return a
        }
        try removeMemoryDoc(companyId: artifact.companyId, source: .artifact, sourceId: artifact.id, now: now)
        guard let company = try company(id: artifact.companyId) else { return }
        let name = (artifact.storedPath as NSString).lastPathComponent
        guard PathBytes.equal(artifact.storedPath, ".brahma/artifacts/\(name)"), !name.isEmpty, !name.hasPrefix(".") else { return }
        let workspace = URL(fileURLWithPath: company.workspacePath, isDirectory: true)
        let fd: Int32
        do { fd = try EngineFiles.openDirectory(workspace: workspace, ".brahma/artifacts") } catch let e as UnsafeEngineFile {
            throw WorkError.invalid("the artifacts folder is unsafe: \(e.problem)")
        }
        defer { closeFD(fd) }
        try EngineFiles.removeEntry(dfd: fd, name: name, shown: workspace.appending(path: artifact.storedPath).path)
    }

    // MARK: Rules

    /// One line, trimmed, 1…`ArtifactPolicy.titleMax` characters.
    static func artifactTitle(_ raw: String) throws -> String {
        let flat = Store.flattened(raw).trimmingCharacters(in: .whitespaces)
        guard !flat.isEmpty else { throw WorkError.invalid(ArtifactMessages.emptyTitle) }
        guard flat.count <= ArtifactPolicy.titleMax else { throw WorkError.invalid(ArtifactMessages.longTitle) }
        return flat
    }

    static func checkArtifactRate(_ db: Database, companyId: String, publisherId: String, now: Date) throws {
        let recent = try Int.fetchOne(db, sql: """
            SELECT COUNT(*) FROM artifact WHERE companyId = ? AND publishedById = ? AND createdAt > ?
            """, arguments: [companyId, publisherId, now.addingTimeInterval(-3600)]) ?? 0
        if recent >= ArtifactPolicy.publishesPerHour { throw WorkError.conflict(ArtifactMessages.rate) }
    }

    /// One past the highest number the company's artifacts or their memory docs (kept, removed, until purged) have used, so a
    /// deleted `AR-<n>` is never handed to a different artifact while a citation of it can still resolve.
    static func nextArtifactNumber(_ db: Database, companyId: String) throws -> Int {
        let rows = try Int.fetchOne(db, sql: "SELECT MAX(number) FROM artifact WHERE companyId = ?", arguments: [companyId]) ?? 0
        let refs = try String.fetchAll(db, sql: "SELECT ref FROM memoryDoc WHERE companyId = ? AND source = ?",
                                       arguments: [companyId, MemorySource.artifact.rawValue])
        // Ruling 50: from the company's counter, with those as its floor.
        return try Store.nextRefNumber(db: db, companyId: companyId, kind: .artifact, floor: max(rows, refs.compactMap(Artifact.parseRef).max() ?? 0))
    }

    /// The resolved source: the workspace's real path, the source's, and the parts between them.
    struct ArtifactSource { var root: String; var resolved: String; var parts: [String] }

    /// `realpath` of the source, which must be inside the resolved workspace, outside `.git`, and outside `.brahma/` unless it
    /// is inside the caller's own leased worktree (`.brahma/wt/<KEY>`, itself a real directory there).
    static func resolveArtifactSource(_ raw: String, base: URL, workspace: URL, ownWorktreeKey: String?) throws -> ArtifactSource {
        let path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty, !path.contains("\0") else { throw WorkError.invalid("give the path of a file or folder to publish") }
        let candidate = PathBytes.isAbsolute(path) ? URL(fileURLWithPath: path) : base.appending(path: path)
        guard let root = realPath(workspace.path) else { throw WorkError.invalid("the company workspace is missing") }
        guard let resolved = realPath(candidate.path) else { throw WorkError.notFound(ArtifactMessages.missing(path)) }
        if resolved == root { throw WorkError.forbidden(ArtifactMessages.engineFolder) }
        guard let parts = PathBytes.components(of: resolved, under: root), !parts.isEmpty else {
            throw WorkError.forbidden(ArtifactMessages.outsideWorkspace)
        }
        if parts.contains(where: { $0.lowercased() == ".git" }) { throw WorkError.forbidden(ArtifactMessages.engineFolder) }
        if parts.first?.lowercased() == ".brahma" {
            guard let key = ownWorktreeKey, parts.count >= 3, parts[1] == "wt", parts[2] == key,
                  let worktree = realPath(GitWorkspace(root: workspace).worktreePath(key: key).path),
                  worktree.lowercased() == (root + "/.brahma/wt/" + key).lowercased(),
                  resolved == worktree || PathBytes.hasPrefix(resolved, dir: worktree) else {
                throw WorkError.forbidden(ArtifactMessages.engineFolder)
            }
        }
        return ArtifactSource(root: root, resolved: resolved, parts: parts)
    }
}

// MARK: The helper's copy (Plan S Task S11)

/// What the engine verified of a staged copy (`Store.recheckStaged`): the artifact's kind, its entry file and its bytes.
struct VerifiedStagedCopy: Equatable {
    var kind: ArtifactKind
    var entryFile: String
    var bytes: Int64
}

extension Store {
    struct StageCall {
        let args: StageCopyArgs
        let principals: PrincipalSet
        let places: HelperTargets
    }

    /// The `stageCopy` call for a resolved source: its mode (a folder; a .gltf, whose folder is the target; else a file), the
    /// source as a verified place under the workspace (a link or a non-regular file swapped in since it was resolved is
    /// refused here, as before), the entry name the engine chose, and the publisher's subjects (`ActionSubject.publish`) with
    /// the reach `HelperReach.of` builds for them (an agent's holds its leased worktree).
    func stageCall(source: ArtifactSource, shown: String, companyId: String, agent: (id: String, worktreeKey: String?)?,
                   neutralName: Bool, remaining: Int64) throws -> StageCall {
        let root = URL(fileURLWithPath: source.root, isDirectory: true)
        let name = source.parts.last ?? ""
        let ext = ArtifactKind.ext(of: name)
        let mode: StageMode
        let target: Place
        do {
            if SandboxPath.kind(source.resolved) == .directory {
                mode = .folder
                target = try Place.verify(URL(fileURLWithPath: source.resolved, isDirectory: true), kind: .directory, under: root)
            } else if ext == "gltf" {
                mode = .gltf
                // The siblings are read from the .gltf's own folder; the .gltf itself must still be a regular file there.
                _ = try Place.verify(URL(fileURLWithPath: source.resolved), kind: .file, under: root)
                let folder = URL(fileURLWithPath: source.resolved).deletingLastPathComponent()
                target = try Place.verify(folder, kind: .directory, under: root)
            } else {
                mode = .file
                target = try Place.verify(URL(fileURLWithPath: source.resolved), kind: .file, under: root)
            }
        } catch let e as WorkError {
            throw e
        } catch {
            throw WorkError.invalid(ArtifactMessages.notRegular)
        }
        let entry = mode == .folder ? "index.html" : (neutralName ? "artifact.\(ext)" : ResourceIntake.sanitizeName(name))
        let args = StageCopyArgs(source: source.resolved, mode: mode, ext: mode == .folder ? "" : ext, entry: entry, remainingQuota: remaining)
        let principals = PrincipalResolver(store: self, ceiling: nil).resolve(.publish(companyId: companyId, agentId: agent?.id))
        guard let workspace = try companyWorkspace(id: companyId) else { throw WorkError.notFound("no such company") }
        var handles: [String: String] = [:]
        for member in principals.members {
            guard case .agent(let a) = member, let row = try self.agent(id: a.agentId), row.companyId == companyId else { continue }
            handles[a.agentId] = row.name
        }
        let keys = agent?.worktreeKey.map { [$0] } ?? []
        let reach = HelperReach.of(principals, workspace: workspace) { a in
            handles[a.agentId].map { HelperReach.AgentLayout(handle: $0, itemKeys: keys) }
        }
        return StageCall(args: args, principals: principals, places: HelperTargets(targets: [target], reach: reach))
    }

    /// A `stageCopy` failure as 4a's refusal: the helper's own refusal codes map to `ArtifactMessages`; anything else (the
    /// helper unavailable, busy, failed, timed out, the policy) refuses the publish with the helper's reason.
    static func stageError(_ error: HelperError, shown: String, usedBefore: Int64) -> WorkError {
        guard case .refused(let r) = error else { return WorkError.invalid("the artifact could not be copied: \(error)") }
        let detail = ReviewDigest.flat(r.detail, max: 100)
        switch r.code {
        case StageCopyOp.notRegular, StageCopyOp.unreadable: return .invalid(ArtifactMessages.notRegular)
        case StageCopyOp.missing: return .notFound(ArtifactMessages.missing(shown))
        case StageCopyOp.unsupported: return .invalid(ArtifactMessages.unsupported(ext: detail))
        case StageCopyOp.playlist: return .invalid(ArtifactMessages.playlist)
        case StageCopyOp.fileCap: return .invalid(ArtifactMessages.fileCap)
        case StageCopyOp.videoCap: return .invalid(ArtifactMessages.videoCap)
        case StageCopyOp.folderCap: return .invalid(ArtifactMessages.folderCap)
        case StageCopyOp.needsIndex: return .invalid(ArtifactMessages.needsIndex)
        case StageCopyOp.folderSymlink: return .invalid(ArtifactMessages.folderSymlink)
        case StageCopyOp.archive: return .invalid(ArtifactMessages.archive)
        case StageCopyOp.largeGLTF: return .invalid(ArtifactMessages.largeGLTF)
        case StageCopyOp.gltfResource: return .invalid(ArtifactMessages.unsupportedGLTF(r.detail))
        case StageCopyOp.gltfMissing: return .notFound("the glTF resource \(detail) is missing")
        case StageCopyOp.mismatch: return .invalid(ArtifactSniffer.mismatch(ext: ReviewDigest.flat(r.detail, max: 20)))
        case StageCopyOp.quota: return .conflict(ArtifactMessages.quota(usedBytes: usedBefore))
        case StageCopyOp.moved: return .conflict(ArtifactMessages.moved)
        default: return .invalid("the artifact could not be copied: \(error)")
        }
    }

    /// The engine's re-check of the helper's quiescent copy (spec §6.4.4, §6.4.6), as it streams each listed file into the
    /// staging folder `stagingFd` (`HelperReply.copy`: regular, one link, the listed size and SHA-256). It never trusts the
    /// helper's verdicts: the result's kind and entry must be the ones the request implies (the entry byte for byte: a
    /// canonically equal spelling is another name; the entry recorded is the engine's own); every name must be valid (one
    /// name for a file or a glTF set, a relative path for a folder), unique, none a `.git` in any case, and none a playlist
    /// or an executable type; a single file is exactly the entry; a folder holds `index.html`; the per-kind, glTF, folder
    /// (count before any copy, bytes as they add up) and quota caps hold; each file whose kind is known has first bytes that
    /// match its extension (`ArtifactSniffer`); and a zip container's central directory, read from the staged copy, passes
    /// the same ratio, size, entry, link and name checks as the helper's (fix round 1: the helper's verdict is not read).
    /// Any mismatch is 4a's refusal.
    static func recheckStaged(_ reply: HelperReply<StageCopyResult>, args: StageCopyArgs, into stagingFd: Int32) throws -> VerifiedStagedCopy {
        let result = reply.result
        let files = reply.files
        let mismatch = WorkError.invalid(ArtifactSniffer.mismatch(ext: args.mode == .folder ? "html" : args.ext))
        let notStored = WorkError.invalid("the artifact could not be stored")
        let entry = args.mode == .folder ? "index.html" : args.entry
        func same(_ a: String, _ b: String) -> Bool { a.utf8.elementsEqual(b.utf8) }
        guard let kind = ArtifactKind(rawValue: result.kind) else { throw mismatch }
        switch args.mode {
        case .folder: guard kind == .html, same(result.entry, entry) else { throw mismatch }
        case .file, .gltf: guard kind == ArtifactKind.from(ext: args.ext), same(result.entry, entry) else { throw mismatch }
        case .openapi: throw notStored
        }
        guard !files.isEmpty, Set(files.map(\.name)).count == files.count, files.contains(where: { same($0.name, entry) }) else {
            throw notStored
        }
        if args.mode != .file, files.count > ArtifactPolicy.maxFiles { throw WorkError.invalid(ArtifactMessages.folderCap) }
        var total: Int64 = 0
        for file in files {
            guard let parts = try? SafeFS.components(file.name) else { throw notStored }
            switch args.mode {
            case .file: guard files.count == 1, parts.count == 1 else { throw notStored }
            case .gltf: guard parts.count == 1, same(file.name, entry) || StageCopyOp.isBareSiblingName(file.name) else { throw notStored }
            case .folder, .openapi: break
            }
            if parts.contains(where: { $0.lowercased() == ".git" }) { throw notStored }
            let ext = ArtifactKind.ext(of: file.name)
            if ArtifactKind.playlistExtensions.contains(ext) { throw WorkError.invalid(ArtifactMessages.playlist) }
            if ArtifactKind.executableExtensions.contains(ext) { throw WorkError.invalid(ArtifactMessages.unsupported(ext: ext)) }
            if ext == "gltf", file.size > StageCopyOp.maxGLTFJSONBytes { throw WorkError.invalid(ArtifactMessages.largeGLTF) }
            let fileKind = ArtifactKind.from(ext: ext)
            let (cap, capMessage) = fileKind == .video ? (Int64(ArtifactPolicy.maxVideoBytes), ArtifactMessages.videoCap)
                : (Int64(ArtifactPolicy.maxFileBytes), ArtifactMessages.fileCap)
            if Int64(file.size) > cap { throw WorkError.invalid(capMessage) }
            total += Int64(file.size)
            if total > args.remainingQuota { throw WorkError.conflict(ArtifactMessages.quota(usedBytes: ArtifactPolicy.companyQuotaBytes - args.remainingQuota)) }
            if args.mode != .file, total > Int64(ArtifactPolicy.maxFolderBytes) { throw WorkError.invalid(ArtifactMessages.folderCap) }
            var archiveRefused = false
            let inspect: ((Int32) -> Bool)? = ArtifactKind.isZipContainer(ext: ext) ? { fd in
                archiveRefused = !Self.zipContainerPasses(fd: fd)
                return !archiveRefused
            } : nil
            let head: Data
            do throws(HelperError) { head = try reply.copy(file, into: stagingFd, inspect: inspect) } catch {
                throw archiveRefused ? WorkError.invalid(ArtifactMessages.archive) : notStored
            }
            if let fileKind, !ArtifactSniffer.matches(kind: fileKind, ext: ext, head: head) {
                throw WorkError.invalid(ArtifactSniffer.mismatch(ext: ext))
            }
        }
        return VerifiedStagedCopy(kind: kind, entryFile: entry, bytes: total)
    }

    /// The staged copy of a zip container (open at `fd`): its central directory claims no more than `ArchiveCaps.maxRatio`
    /// times its size, nor more than `StageCopyOp.archiveUncompressed` in all or `ArchiveCaps.maxEntries` entries, and holds
    /// no link and no unsafe name (the helper's `checkContent` rule, run again by the engine on its own copy).
    static func zipContainerPasses(fd: Int32) -> Bool {
        let stats: ArchiveStats
        do { stats = try ArchiveRatio.stats(fd: fd) } catch { return false }
        return stats.ratio <= Double(ArchiveCaps.maxRatio) && stats.uncompressedBytes <= StageCopyOp.archiveUncompressed
            && stats.entries <= ArchiveCaps.maxEntries && !stats.hasSymlink && !stats.hasUnsafeName
    }
}
