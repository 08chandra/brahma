import Foundation
import BrahmaCore

/// A chip in a ref header or card: `UNCOMMITTED`, `LIVE`, `TAINTED · <reason>`, `REDACTED`, `LEASED BY @h`, `AS SHARED @sha · VIEW
/// LATEST`, `HIDDEN CHARACTERS`, `UNVERIFIED`. Tones follow the Global Constraints' color tokens (warning `.warn`, LIVE `.busy`,
/// locked and purged `.idle`).
public struct RefChip: Equatable, Sendable {
    var text: String
    /// Plan G12b: the chip as drawn; `isLive` and `isUncommitted` for the Changes header's filtering.
    public func shownText(_ gate: DisplayGate) -> Shown { gate.line(text) }
    public var isLive: Bool { text == "LIVE" }
    public var isUncommitted: Bool { text == "UNCOMMITTED" }
    public var tone: PreviewTone
    public init(text: String, tone: PreviewTone) { self.text = text; self.tone = tone }
}

/// The preview header's actions for the opened ref (collab design §1.5).
public enum RefAction: Equatable, Sendable, CaseIterable {
    case copyRef, shareTo, askToExplain, saveAs, openInChat, viewOriginal, vouch, purge
}

public struct RefHeader: Equatable, Sendable {
    public var title: String
    public var subtitle: String
    public var chips: [RefChip]
    public var actions: [RefAction]
    public init(title: String, subtitle: String, chips: [RefChip], actions: [RefAction]) {
        self.title = title; self.subtitle = subtitle; self.chips = chips; self.actions = actions
    }
}

/// What the OPENED tab (or the chat inspector) draws for a ref, one case per renderer (collab design §1.3).
public enum RefContent: Equatable, Sendable {
    case code(lines: [[CodeSpan]], firstLine: Int, highlight: LineRange?, hasHidden: Bool)
    case diff(DiffModel, live: Bool, updated: String?)
    /// C6b: a live item diff in the OPENED tab — drawn from `AppModel.changes` (`ChangesTabModel`: the engine's live stream, gated per
    /// yield, with the compare picker, split view, stops and review markers), never a one-shot parse.
    case changes(key: String, compare: CompareMode)
    case file(FileBody, provenance: Provenance)
    case item(itemId: String)
    case ask(askId: String)
    case kb(markdown: String, revision: String, backlinks: [Backlink])
    case preview(surfaceId: String, path: String, viewport: PreviewViewport, builtBy: String)
    case run(lines: [[AnsiSpan]], footer: String)
    case release(Release)
    case thread(root: Message, replies: [Message])
    case agentNow(AgentNowModel)
    /// `fact:<query>` and `sprint:<n>`: printed through `FactsResolver.block`.
    case fact(FactAnswer)
    /// A `show` answer: the agent's note (gated), its claims with their citations, the refs, the citation verdict and who answered.
    /// `refNotes` are the agent's per-ref notes, gated as final strings (impersonation flagged, a value withholds the note); the refs
    /// themselves carry no `note` parameter.
    /// Ruling C7a-1: `concierge` is set only when the engine's concierge wrote the answer (its sender id), never from a name.
    /// Item 27 (C7a M5): `refLabels` is one `RefChipLabel` per ref (gated final strings), what the chips show.
    case answer(note: String, claims: [Claim], refs: [WorkRef], refNotes: [String?], verified: Bool, by: String, concierge: Bool, refLabels: [String])
    case unavailable(String)
}

public struct RefBody: Equatable, Sendable {
    public var header: RefHeader
    public var content: RefContent
    /// Final wave B6 (item 18): the owner's SHARED / MENTIONED / READ BY footer (nil when it could not be read, or nothing shows).
    public var footer: RefFooter?
    /// Item 18: a Handbook page's revisions, newest first, for the picker (empty for any other kind).
    public var revisions: [RefRevisionChoice] = []
    /// Item 18: the MergeRow chips of an item's diff (its check, its merge request and where it stands).
    public var mergeChips: [RefMergeChip] = []
    /// Item 18: the note strip of the step shown, when a show answer opened it (gated; nil otherwise).
    public var stepNote: String?
    public init(header: RefHeader, content: RefContent, footer: RefFooter? = nil) { self.header = header; self.content = content; self.footer = footer }
}

/// What a render needs beyond the store: the owner's stored secret values (from the injected `AppModel.secretVault`, never the
/// Keychain in tests), the data home, the archive and PDF reader, the owner's time zone, a confined root for per-open file
/// copies, the agent handles and the clock.
public struct RefRenderContext: Sendable {
    public var companyId: String
    /// Ruling C6-2(b): the owner principal every owner-only Store call takes (only an owner surface has one).
    public var owner: OwnerPrincipal
    /// Ruling G-R (a): the company's display gate, read (`AppModel.freshDisplayGate(for:)`). It carries the stored values
    /// opaquely: a render hands them to the engine's gated reads (`Store.renderRef`, `gatedBytes`) and gates its strings
    /// through `textGate`; no caller reads the vault for a render.
    let gate: DisplayGate
    /// `gate`'s matcher (present: a context is made only from a gate whose values were read).
    let textGate: GlobalSearch.TextGate
    /// The values `gate` carries, for the engine's gated reads.
    var knownValues: [(name: String, value: String)] { gate.values ?? [] }
    public var paths: BrahmaPaths
    public var archives: any ArchiveReader
    public var timeZone: TimeZone
    public var tempRoot: URL
    public var handles: [String: String]
    public var now: Date
    /// The name prefix of this surface's copies under `tempRoot` (`open-tab`, `open-inspector`, `card`), so one surface's cleanup never
    /// removes another's copy.
    var scratchPrefix: String

    /// Throws (the refusal every render shows) when `gate`'s values were not read.
    init(companyId: String, owner: OwnerPrincipal, gate: DisplayGate, paths: BrahmaPaths, archives: any ArchiveReader,
         timeZone: TimeZone, tempRoot: URL, handles: [String: String], now: Date, scratchPrefix: String = "open-tab") throws {
        guard let textGate = gate.textGate, gate.values != nil else { throw WorkError.forbidden(RefRenderContext.unreadRefusal) }
        self.companyId = companyId; self.owner = owner; self.scratchPrefix = scratchPrefix; self.gate = gate; self.textGate = textGate
        self.paths = paths; self.archives = archives; self.timeZone = timeZone; self.tempRoot = tempRoot
        self.handles = handles; self.now = now
    }

    /// This context over another gate (a test seam; throws as `init` does).
    func replacingGate(_ gate: DisplayGate) throws -> RefRenderContext {
        try RefRenderContext(companyId: companyId, owner: owner, gate: gate, paths: paths, archives: archives, timeZone: timeZone,
                             tempRoot: tempRoot, handles: handles, now: now, scratchPrefix: scratchPrefix)
    }

    public static let unreadRefusal = "REFUSED · the stored secrets can't be read"
}

/// One body per kind (collab design §1.3). Bytes come only through `Store.renderRef` (C2b-carry Ruling 42: `gatedBytes`); every
/// final display string is gated against the stored values (`GlobalSearch.TextGate`, Rulings 53–55); every open writes a
/// `refRead(via:)` row; nothing here runs on the main actor.
public enum RefBodies {
    public static let unavailableText = "NO LONGER AVAILABLE"
    /// Plan G12a: as drawn.
    public static let shownUnavailableText: Shown = .engine("NO LONGER AVAILABLE")
    public static let memoryText = "OPEN THIS IN THE MEMORY BROWSER"
    public static let channelText = "OPEN IN CHAT"
    /// Lines longer than this (UTF-8 bytes) are cut with `…` in `CodeView` (design §4.6).
    public static let maxLineBytes = 4096
    /// What a code or thread body may weigh (text over it is cut).
    public static let maxTextBytes = 2_097_152
    /// Lines a rendered file shows at most (the pinned `RefLimits` row: 20 000); the rest is one marker line (M2).
    public static let maxLines = 20_000

    /// The body of `resolved` for the owner, off the main actor. `via` names the read (`Store.tabReadVia`, `inspectorReadVia`); nil
    /// renders without recording a read (a card).
    public static func body(for resolved: ResolvedRef, store: Store, companyId: String, context: RefRenderContext,
                            via: String? = Store.tabReadVia) async throws -> RefBody {
        try await Task.detached(priority: .userInitiated) {
            try bodyNow(for: resolved, store: store, companyId: companyId, context: context, via: via)
        }.value
    }

    /// `body(for:)`, synchronously (the caller is already off the main actor). Final wave B6 (item 18): a body that drew something
    /// carries the owner's footer, a Handbook page its revisions and an item's diff its MergeRow chips; reading any of them
    /// failing leaves it out (never the body).
    public static func bodyNow(for resolved: ResolvedRef, store: Store, companyId: String, context ctx: RefRenderContext, via: String?) throws -> RefBody {
        var body = try contentBody(for: resolved, store: store, companyId: companyId, context: ctx, via: via)
        if case .unavailable = body.content { return body }
        let gate = ctx.textGate
        let ref = resolved.ref
        if let footer = try? footer(for: ref, store: store, companyId: companyId, ctx: ctx, gate: gate), !footer.isEmpty { body.footer = footer }
        if case .kb = body.content { body.revisions = (try? kbRevisions(path: ref.id, store: store, companyId: companyId, ctx: ctx, gate: gate)) ?? [] }
        if ref.kind == .diff, let key = ref.itemKey ?? (ref.id.isEmpty ? nil : ref.id) {
            body.mergeChips = (try? mergeChips(itemKey: key, store: store, companyId: companyId, gate: gate)) ?? []
        }
        return body
    }

    static func contentBody(for resolved: ResolvedRef, store: Store, companyId: String, context ctx: RefRenderContext, via: String?) throws -> RefBody {
        let gate = ctx.textGate
        guard resolved.visibility == .full, resolved.state != .purged else {
            return RefBody(header: RefHeader(title: "", subtitle: "", chips: [], actions: []), content: .unavailable(unavailableText))
        }
        let ref = resolved.ref
        func header(chips extra: [RefChip] = [], hasHidden: Bool = false, live: Bool = false, actions: [RefAction]? = nil) -> RefHeader {
            self.header(for: resolved, store: store, companyId: companyId, gate: gate, displayGate: ctx.gate, extra: extra, hasHidden: hasHidden,
                        live: live, actions: actions)
        }
        func unavailable(_ text: String = unavailableText) -> RefBody { RefBody(header: header(), content: .unavailable(text)) }
        func read() throws {
            if let via { try store.recordOwnerRead(companyId: companyId, ref: ref, via: via, tainted: resolved.tainted, now: ctx.now, owner: ctx.owner) }
        }
        func render() throws -> RefRender {
            try store.renderRef(companyId: companyId, ref: ref, knownValues: ctx.knownValues, paths: ctx.paths, archives: ctx.archives, via: via, now: ctx.now,
                                owner: ctx.owner)
        }
        do {
            switch ref.kind {
            case .memory:
                return unavailable(memoryText)
            case .channel:
                return unavailable(channelText)
            case .file, .resource:
                let r = try render()
                return try fileBody(r, resolved: resolved, header: header, ctx: ctx, gate: gate)
            case .artifact:
                // M10: the entry file's bytes through the gate (`renderRef` → `gatedBytes`), copied for 4a's `FileBody`; never the
                // workspace folder itself.
                let r = try render()
                // Plan G4 (H4): a web artifact's page loads its folder's other files too, so each is staged through `gatedBytes`.
                if let n = Int(ref.id), let a = try store.artifact(companyId: companyId, number: n),
                   a.kind == .html || (a.kind == .image && ArtifactKind.ext(of: a.entryFile) == "svg"),
                   !r.data.prefix(OpenRefLimits.binarySniffBytes).contains(0) {
                    return try artifactWebBody(r, artifact: a, resolved: resolved, header: header, store: store, ctx: ctx)
                }
                return try fileBody(r, resolved: resolved, header: header, ctx: ctx, gate: gate)
            case .diff:
                // C6b: in the OPENED tab a live item diff is the changes model's (one stream, the read recorded here); the inspector
                // and cards keep a one-shot render.
                if via == Store.tabReadVia, !ref.id.isEmpty, let compare = CompareMode(ref: ref), compare.isLive {
                    try read()
                    // I-4 / M-3 / Ruling C6b-1: the static header keeps the resolver's UNCOMMITTED and TAINTED chips (never less than
                    // that warning); once the model has a snapshot, `AppModel.liveOpenedBody` replaces them with the model's per yield
                    // (LIVE/STALE, TAINTED with the gated reason, TRUNCATED, HIDDEN CHARACTERS).
                    return RefBody(header: header(), content: .changes(key: ref.id, compare: compare))
                }
                let r = try render()
                let live = ref.isWorktree && ref.params["snapshot"] == nil
                // Fix round 1 (I-1): drawn only when the engine's reading of the same patch agrees; never LIVE when refused.
                guard var model = verifiedDiff(patch: redacted(r.text ?? "", knownValues: ctx.knownValues), gate: gate) else {
                    return RefBody(header: header(), content: .unavailable(ChangesTabModel.unverifiedText))
                }
                // Final wave B3 (item 19, C7a m-3): the engine's cut (`SafeGit.maxDiffLines`, the resolver's `.tooLarge`) marks the
                // model cut like the parse's own, and the header warns (TRUNCATED), not only the pane's grey note.
                if resolved.state == .tooLarge { model.truncated = true }
                return RefBody(header: header(chips: truncationChips(model), hasHidden: model.hasHidden, live: live),
                               content: .diff(model, live: live, updated: live ? "updated just now" : nil))
            case .commit:
                let r = try render()
                let text = redacted(r.text ?? "", knownValues: ctx.knownValues)
                // Fix round 1 (I-1): verified against the engine's reading of the same text, else nothing of it is drawn.
                guard var model = verifiedDiff(patch: text, gate: gate) else {
                    return RefBody(header: header(), content: .unavailable(ChangesTabModel.unverifiedText))
                }
                if resolved.state == .tooLarge { model.truncated = true }  // item 19
                var h = header(chips: truncationChips(model), hasHidden: model.hasHidden)
                if let subject = text.split(separator: "\n", maxSplits: 1).first {
                    // The assembled string is what is gated (Ruling 55), never its parts.
                    h.subtitle = gate.final([String(subject), resolved.subtitle].filter { !$0.isEmpty }.joined(separator: " · "), max: SafeTitle.max)
                        ?? h.subtitle
                }
                return RefBody(header: h, content: .diff(model, live: false, updated: nil))
            case .item:
                guard let item = try store.workItem(companyId: companyId, key: ref.id) else { return unavailable() }
                try read()
                return RefBody(header: header(), content: .item(itemId: item.id))
            case .ask:
                guard let n = Int(ref.id), let ask = try store.asks(companyId: companyId).first(where: { $0.number == n }) else { return unavailable() }
                try read()
                return RefBody(header: header(), content: .ask(askId: ask.id))
            case .kb:
                guard let view = try store.kbRead(companyId: companyId, reader: .owner, path: ref.id, section: ref.params["section"]) else {
                    return unavailable()
                }
                let backlinks = try store.backlinks(companyId: companyId, ref: ref, reader: .owner)
                try read()
                // I4: the renderer's plain-text projection is what the owner reads; a value it joins withholds the page whole.
                let markdown = kbMarkdown(view.text, gate: gate)
                return RefBody(header: header(hasHidden: InvisibleMarkers.holdsHidden(markdown)),
                               content: .kb(markdown: markdown, revision: String(view.revision), backlinks: backlinks))
            case .preview:
                guard let params = PreviewRefParams.validate(path: ref.params["path"], viewport: ref.params["viewport"]),
                      let viewport = try? PreviewViewport.parse(params["viewport"] ?? "desktop"),
                      let surface = try store.previewSurfaces(companyId: companyId).first(where: { $0.name == ref.id }) else { return unavailable() }
                try read()
                let builtBy = surface.setById == "owner" ? "owner" : "@" + (ctx.handles[surface.setById] ?? surface.setById)
                return RefBody(header: header(), content: .preview(surfaceId: surface.id, path: params["path"] ?? "/", viewport: viewport, builtBy: builtBy))
            case .run:
                let r = try render()
                let text = cut(r.text ?? "")
                // I4: ANSI is parsed first; each line's visible text is then gated as the final string (a value an escape split is
                // whole again here) and withheld when it holds one.
                let lines = AnsiText.parse(text).map { spans -> [AnsiSpan] in
                    gate.holdsSecret(spans.map(\.text).joined()) ? [AnsiSpan(text: "(withheld)")] : spans
                }
                return RefBody(header: header(hasHidden: InvisibleMarkers.holdsHidden(text)),
                               content: .run(lines: lines, footer: gate.final(resolved.subtitle, max: SafeTitle.max) ?? ""))
            case .release:
                let refText = ref.id.hasPrefix("R-") ? ref.id : "R-\(ref.id)"
                guard let release = try store.release(companyId: companyId, ref: refText) else { return unavailable() }
                try read()
                return RefBody(header: header(), content: .release(release))
            case .message, .thread:
                let t = try store.thread(companyId: companyId, rootId: ref.id, reader: .owner)
                try read()
                func clean(_ m: Message) -> Message {
                    var m = m
                    let text = cut(m.text)
                    // I4: the text as the view shows it (verbatim, or its markdown projection) withheld whole when it holds a value.
                    m.text = SafeMarkdown.holdsSecret(text, gate: gate) ? withheldText : text
                    return m
                }
                let root = clean(t.root), replies = t.replies.map(clean)
                let hidden = ([root] + replies).contains { InvisibleMarkers.holdsHidden($0.text) }
                return RefBody(header: header(hasHidden: hidden), content: .thread(root: root, replies: replies))
            case .agent:
                let model = try agentNow(resolved, store: store, companyId: companyId, ctx: ctx, gate: gate)
                try read()
                var chips: [RefChip] = []
                if let tainted = model.taintedBy, let shown = gate.final(tainted.uppercased(), max: SafeTitle.max) { chips.append(RefChip(text: shown, tone: .warn)) }
                // Fix round 1 (I-1): the live diff's chips (LIVE among them) are the CHANGES model's, on the diff itself.
                return RefBody(header: header(chips: chips), content: .agentNow(model))
            case .sprint, .fact:
                guard let answer = try FactsResolver(store: store).answer(for: ref, companyId: companyId, reader: .owner, now: ctx.now, gate: gate) else {
                    return unavailable()
                }
                try read()
                return RefBody(header: header(), content: .fact(answer))
            }
        } catch let e as WorkError {
            // A refusal of the gate or the store: the owner sees the engine's words (never a value), nothing is drawn.
            return RefBody(header: header(), content: .unavailable(gate.final(e.message, max: 400) ?? unavailableText))
        }
    }

    // MARK: Files

    static func fileBody(_ r: RefRender, resolved: ResolvedRef, header: ([RefChip], Bool, Bool, [RefAction]?) -> RefHeader,
                         ctx: RefRenderContext, gate: GlobalSearch.TextGate) throws -> RefBody {
        let ext = r.ext.lowercased()
        let kind = ArtifactKind.from(ext: ext)
        let binary = r.data.prefix(OpenRefLimits.binarySniffBytes).contains(0)
        // Fix round 1 (I-2a): a ref with a line range is always code with its range (an `.html` file's lines too), never the page.
        let isCode = !binary && (kind == nil || kind == .code || kind == .text || resolved.ref.range != nil)
        if isCode {
            // The bytes are the gate's (a pattern already redacted by `renderRef`).
            let text = String(decoding: r.data.prefix(maxTextBytes), as: UTF8.self)
            var raw = CodeHighlighter.splitLines(cutLines(text))
            if raw.count > 1, raw.last?.isEmpty == true { raw.removeLast() }
            // M2: the pinned line cap, with one marker line for the rest.
            let truncated = raw.count > maxLines
            let more = raw.count - maxLines
            if truncated { raw = Array(raw.prefix(maxLines)) }
            var lines = CodeHighlighter.highlight(raw.joined(separator: "\n"), language: CodeLanguage.detect(path: resolved.ref.kind == .file ? resolved.ref.id : "x.\(ext)"))
            if truncated { lines.append([CodeSpan(text: "\u{2026} \(more) more lines", kind: .comment)]) }
            let hidden = CodeHighlighter.hasHidden(lines)
            return RefBody(header: header(truncated ? [RefChip(text: "TRUNCATED", tone: .warn)] : [], hidden, false, nil),
                           content: .code(lines: lines, firstLine: 1, highlight: resolved.ref.range, hasHidden: hidden))
        }
        // Anything else: a per-open confined copy for 4a's `FileBody` (agent and outside files open out of process: `effectiveMode`).
        let dir = ctx.tempRoot.appending(path: "\(ctx.scratchPrefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let name = fileName(for: resolved.ref, ext: ext)
        let url = dir.appending(path: name)
        try r.data.write(to: url, options: [.withoutOverwriting])
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        let body = FileBody.make(url: url, kind: kind ?? .text, root: dir)
        var actions: [RefAction]? = nil
        if resolved.ref.kind == .resource, resolved.state == .redacted { actions = defaultActions(for: resolved) + [.viewOriginal] }
        return RefBody(header: header([], false, false, actions), content: .file(body, provenance: renderProvenance(resolved)))
    }

    /// Plan G4 (H4): a web artifact (HTML, SVG) as a per-open confined copy of its whole folder: the entry from `renderRef` (already
    /// through the gate), every other regular file read through `SafeFS` (no link followed) and passed through `Store.gatedBytes`,
    /// within `ArtifactPolicy`'s caps. Dot files, links and anything not a regular file are left out. Any refusal (a stored value, a
    /// pattern that can't be redacted here, an unscannable PDF, a cap) refuses the whole artifact with the gate's words.
    static func artifactWebBody(_ r: RefRender, artifact a: Artifact, resolved: ResolvedRef, header: ([RefChip], Bool, Bool, [RefAction]?) -> RefHeader,
                                store: Store, ctx: RefRenderContext) throws -> RefBody {
        guard let company = try store.company(id: a.companyId) else { throw WorkError.notFound(unavailableText) }
        let workspace = URL(fileURLWithPath: company.workspacePath, isDirectory: true)
        let folder = workspace.appending(path: a.storedPath, directoryHint: .isDirectory)
        let entry = a.entryFile.split(separator: "/").map(String.init)
        guard !entry.isEmpty, entry.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { throw WorkError.notFound(unavailableText) }
        // The folder's regular files, by relative path (lstat: a link is never followed or listed).
        var files: [[String]] = []
        if let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                                                       options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
            for case let url as URL in walker {
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values?.isSymbolicLink != true, values?.isRegularFile == true else { continue }
                let rel = Array(url.standardizedFileURL.pathComponents.dropFirst(folder.standardizedFileURL.pathComponents.count))
                guard !rel.isEmpty, rel.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") }) else { continue }
                files.append(rel)
                if files.count > ArtifactPolicy.maxFiles {
                    throw WorkError.forbidden("\(a.ref) has more than \(ArtifactPolicy.maxFiles) files, so it isn't shown here")
                }
            }
        }
        let dir = ctx.tempRoot.appending(path: "\(ctx.scratchPrefix)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        func place(_ rel: [String], _ data: Data) throws {
            var url = dir
            for part in rel.dropLast() { url = url.appending(path: part, directoryHint: .isDirectory) }
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let file = url.appending(path: rel[rel.count - 1], directoryHint: .notDirectory)
            try data.write(to: file, options: [.withoutOverwriting])
            try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
        }
        do {
            try place(entry, r.data)
            let fs = try SafeFS(workspace: workspace, ownHandle: nil)
            var total = Int64(r.data.count)
            for rel in files where rel != entry {
                let data: Data
                do {
                    data = try fs.open(workspacePath: "\(a.storedPath)/\(rel.joined(separator: "/"))", maxBytes: ArtifactPolicy.maxFileBytes).readAll()
                } catch SafeFSError.tooLarge {
                    throw WorkError.forbidden("a file in \(a.ref) is over the size an artifact file may be, so it isn't shown here")
                }
                total += Int64(data.count)
                guard total <= Int64(ArtifactPolicy.maxFolderBytes) else {
                    throw WorkError.forbidden("\(a.ref) is over the size an artifact may be, so it isn't shown here")
                }
                let ext = ArtifactKind.ext(of: rel[rel.count - 1])
                let gated = try store.gatedBytes(data, ext: ext, canonical: a.ref, companyId: a.companyId, archives: ctx.archives,
                                                 knownValues: ctx.knownValues, paths: ctx.paths)
                // A pattern is redacted only in the entry (`renderRef`); in a file the page loads it refuses the artifact.
                if case .pattern = gated.verdict {
                    throw WorkError.forbidden("a file in \(a.ref) holds what looks like a secret, so it isn't shown here")
                }
                // A vouched PDF's flattened copy keeps the original's name (the page links to that name).
                try place(rel, gated.data)
            }
        } catch {
            ContainedRemoval.removeTree(dir, below: ctx.tempRoot)
            if let e = error as? WorkError { throw e }
            throw WorkError.forbidden("\(a.ref) couldn't be read safely, so it isn't shown here")
        }
        var url = dir
        for part in entry.dropLast() { url = url.appending(path: part, directoryHint: .isDirectory) }
        url = url.appending(path: entry[entry.count - 1], directoryHint: .notDirectory)
        let body = FileBody.make(url: url, kind: a.kind, root: dir)
        return RefBody(header: header([], false, false, nil), content: .file(body, provenance: renderProvenance(resolved)))
    }

    /// An engine-made file name for the copy: the path's last component for a file (its own characters are never trusted: only
    /// `[A-Za-z0-9._-]` survive), `F-<n>.<ext>` for a resource.
    static func fileName(for ref: WorkRef, ext: String) -> String {
        let safeExt = ext.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        if ref.kind == .resource { return "F-\(ref.id)" + (safeExt.isEmpty ? "" : ".\(safeExt)") }
        let last = ref.id.split(separator: "/").last.map(String.init) ?? "file"
        var base = String(last.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-") })
        if base.isEmpty || base.hasPrefix(".") { base = "file" + base }
        if !safeExt.isEmpty, !base.lowercased().hasSuffix(".\(safeExt)") { base += ".\(safeExt)" }
        return base
    }

    // MARK: Header

    static func header(for resolved: ResolvedRef, store: Store, companyId: String, gate: GlobalSearch.TextGate, displayGate: DisplayGate,
                       extra: [RefChip], hasHidden: Bool, live: Bool, actions: [RefAction]?) -> RefHeader {
        let ref = resolved.ref
        let title = askTitle(for: ref, store: store, companyId: companyId, gate: displayGate)
            ?? gate.final(resolved.title, max: SafeTitle.max).flatMap { $0.isEmpty ? nil : $0 }
            ?? gate.final(ref.canonical, max: SafeTitle.max) ?? ref.kind.rawValue
        let subtitle = gate.final(resolved.subtitle, max: SafeTitle.max) ?? ""
        var chips: [RefChip] = []
        func chip(_ text: String, _ tone: PreviewTone) {
            if let shown = gate.final(text, max: SafeTitle.max), !shown.isEmpty { chips.append(RefChip(text: shown, tone: tone)) }
        }
        if (ref.kind == .file || ref.kind == .diff), ref.isWorktree, ref.params["snapshot"] == nil || ref.kind == .file { chip("UNCOMMITTED", .warn) }
        if live { chip("LIVE", .busy) }
        if resolved.tainted { chip("TAINTED · \(resolved.taintReason ?? "outside content")", .warn) }
        if resolved.state == .redacted { chip("REDACTED", .warn) }
        if (ref.kind == .file || ref.kind == .diff), let key = ref.itemKey,
           let lease = try? store.lease(companyId: companyId, key: key), let agent = try? store.agent(id: lease.agentId), agent.companyId == companyId {
            chip("LEASED BY @\(agent.name)", .idle)
        }
        if resolved.newer != nil, let rev = ref.rev { chip("AS SHARED @\(rev.prefix(7)) · VIEW LATEST", .idle) }
        if hasHidden { chip("HIDDEN CHARACTERS", .warn) }
        chips.append(contentsOf: extra)
        return RefHeader(title: title, subtitle: subtitle, chips: chips, actions: actions ?? defaultActions(for: resolved))
    }

    /// Copy ref, Share to… and Ask to explain always; Save As… for what exports; Open in chat for messages; Vouch for tainted
    /// items and files; Purge for pinned bytes (owner only: no agent tool reaches `purge` or `viewOriginal`).
    static func defaultActions(for resolved: ResolvedRef) -> [RefAction] {
        var out: [RefAction] = [.copyRef, .shareTo, .askToExplain]
        let kind = resolved.ref.kind
        if [.file, .diff, .commit, .item, .ask, .kb, .memory, .run, .message, .artifact, .resource].contains(kind) { out.append(.saveAs) }
        if kind == .message || kind == .thread { out.append(.openInChat) }
        if resolved.tainted, [.item, .file, .diff, .resource].contains(kind) { out.append(.vouch) }
        if [.file, .diff, .commit, .resource, .artifact].contains(kind) { out.append(.purge) }
        return out
    }

    // MARK: Answers

    /// A `show` answer's body (design §2.4): the note gated as one final string (a stored value withholds it whole), its claims
    /// through `CitationCheck` (uncited sentences listed with no citation), UNVERIFIED when the citations don't hold, and the
    /// answerer named: the concierge's answers are the concierge's, never engine text (C4c, Ruling 60).
    public static func answerBody(message: Message, refs: [WorkRef], by: String, gate: GlobalSearch.TextGate,
                                  title: String? = nil) -> RefBody {
        // M7: a note holding a value (as written, or in any spelling the gate checks) is withheld whole, as the engine does.
        let note = gate.holdsSecret(message.text) ? ShowLimits.withheldNote : message.text
        // I2: the per-ref notes (agent-written) gated as final strings, impersonation flagged; the refs lose the note parameter.
        let refNotes = Self.refNotes(refs, senderId: message.senderId, gate: gate)
        let refs = refs.map(OpenedRef.stripped)
        // Item 27 (C7a M5): the chips' labels, gated final strings (never the kind alone unless the canonical holds a value).
        let refLabels = refs.map { RefChipLabel.text(for: $0, gate: gate) }
        let citation = CitationCheck.verify(note: note, refCount: refs.count)
        let verified = message.answerVerified ?? citation.verified
        let claims = citation.claims + citation.uncited.map { Claim(text: $0, cites: []) }
        // Ruling C7a-1: the engine's sender id alone says the concierge answered; a name (`@concierge-helper`, "Brahma") never does.
        let concierge = message.senderId == ConciergeCaps.agentId
        let who = concierge ? "Brahma (concierge)" : by
        var chips: [RefChip] = []
        if !verified { chips.append(RefChip(text: "UNVERIFIED", tone: .warn)) }
        if message.taintedOrigin || message.fromTaintedSession {
            chips.append(RefChip(text: gate.final("TAINTED · \(message.taintSource ?? "outside content")", max: SafeTitle.max) ?? "TAINTED", tone: .warn))
        }
        if message.flag == OwnerImpersonation.flag || OwnerImpersonation.flags(text: note, sender: .agent(message.senderId)) {
            chips.append(RefChip(text: "CLAIMS TO BE THE OWNER · UNVERIFIED", tone: .warn))
        }
        let shownTitle = title.flatMap { gate.final($0, max: SafeTitle.max) } ?? "answered"
        let header = RefHeader(title: shownTitle, subtitle: gate.final("from \(who)", max: SafeTitle.max) ?? "answer", chips: chips,
                               actions: [.copyRef, .shareTo, .askToExplain, .openInChat])
        return RefBody(header: header, content: .answer(note: note, claims: claims, refs: refs, refNotes: refNotes, verified: verified, by: who,
                                                        concierge: concierge, refLabels: refLabels))
    }

    /// Ruling C7a-1: how a view names an answer's author — "Concierge" only when the engine's flag says so, else the author as
    /// the engine wrote it (`@handle`).
    public static func authorLabel(by: String, concierge: Bool) -> String {
        concierge ? "Concierge" : by
    }

    // MARK: Agent now

    static func agentNow(_ resolved: ResolvedRef, store: Store, companyId: String, ctx: RefRenderContext, gate: GlobalSearch.TextGate) throws -> AgentNowModel {
        guard let agent = try store.agents(companyId: companyId).first(where: { $0.name == resolved.ref.id }) else {
            throw WorkError.notFound(Store.refUnavailable)
        }
        let key = try store.leasedItemKey(companyId: companyId, agentId: agent.id, owner: ctx.owner)
        var liveDiff: DiffModel?
        var liveChips: [RefChip] = []
        var liveRefusal: String?
        if let key, let snapshot = try? store.changesSnapshot(companyId: companyId, key: key, compare: .main, reader: .owner,
                                                               knownValues: ctx.knownValues, now: ctx.now) {
            // Fix round 1 (I-1): the snapshot's own patch (gated by the engine), verified against its sections exactly as the
            // CHANGES tab does, with that model's chips. R2-4 (final wave B3, item 15): the chips are built over the VERIFIED diff
            // (nil when refused), so a refused live diff carries the refusal state and never LIVE.
            let parsed = DiffModel.parse(patch: snapshot.patch, gate: gate)
            let problem = ChangesTabModel.verify(parsed, paths: snapshot.sectionPaths, hunks: snapshot.sectionHunks)
            let verified = AgentNowModel.verifiedLiveDiff(parsed, paths: snapshot.sectionPaths, hunks: snapshot.sectionHunks,
                                                          chips: ChangesTabModel.chips(for: snapshot, diff: problem == nil ? parsed : nil, live: true, gate: gate))
            (liveDiff, liveRefusal, liveChips) = (verified.diff, verified.refusal, verified.chips)
        }
        let turn = try store.lastTurn(agentId: agent.id)
        var stream: (turnId: String?, running: Bool, lines: [TurnStreamLine]) = (nil, false, [])
        if let turn {
            let events = try store.turnEvents(agentId: agent.id, turnId: turn.id, kinds: TurnStream.kinds, limit: TurnStream.maxLines)
            stream = (turn.id, turn.outcome == .inProgress && turn.endedAt == nil,
                      TurnStream.lines(events: events, agentId: agent.id, turnId: turn.id, timeZone: ctx.timeZone).map { line in
                          var l = line
                          l.text = gate.final(line.text, max: 400) ?? "(withheld)"
                          return l
                      })
        }
        let activity = try store.agentActivity(companyId: companyId, agentId: agent.id, limit: AgentNowModel.activityLines, owner: ctx.owner)
            .map { gate.final(ActivityText.line($0, handles: ctx.handles), max: 400) ?? "(withheld)" }
        let share = try store.agentUsageShareToday(agentId: agent.id, now: ctx.now, owner: ctx.owner)
        let requests = try store.showRequestsAwaitingTurn(agentId: agent.id).map { gate.final($0.query, max: ShowResolver.maxQuery) ?? "(withheld)" }
        let taint = turn.flatMap { $0.taintedAt != nil ? $0.taintSource : nil } ?? (agent.state == .running ? turn?.taintSource : nil)
        return AgentNowModel(handle: "@\(agent.name)", role: gate.final(agent.role, max: SafeTitle.max) ?? "", state: AgentBadge.label(agent),
                             item: key, liveDiff: liveDiff, stream: stream, activity: activity,
                             usageShare: AgentNowModel.usageText(share: share), openRequests: requests,
                             taintedBy: AgentNowModel.taintText(source: taint).flatMap { gate.final($0, max: SafeTitle.max) },
                             liveChips: liveChips, liveRefusal: liveRefusal)
    }

    /// Item 19 (C7a m-3): the warning chip of a diff cut by the engine or by the parse.
    static func truncationChips(_ model: DiffModel) -> [RefChip] {
        model.truncated ? [RefChip(text: "TRUNCATED", tone: .warn)] : []
    }

    /// Fix round 1 (I-1): a static diff or commit parsed for drawing only when the engine's identity of the same text
    /// (`ChangesPatch.identity`: section paths, hunk starts and counts) agrees with the parse; nil (refused) otherwise. A parse
    /// cut at `maxLines` is checked by `verifiedTruncated` (Ruling C7a-2) and shown marked truncated.
    public static func verifiedDiff(patch: String, gate: GlobalSearch.TextGate, maxLines: Int = DiffModel.defaultMaxLines) -> DiffModel? {
        let model = DiffModel.parse(patch: patch, gate: gate, maxLines: maxLines)
        let engine = ChangesPatch.identity(patch)
        if model.truncated { return verifiedTruncated(model, paths: engine.paths, hunks: engine.hunks) ? model : nil }
        return ChangesTabModel.verify(model, paths: engine.paths, hunks: engine.hunks) == nil ? model : nil
    }

    /// Ruling C7a-2 (fail closed): a parse cut at its line cap covers a prefix of the engine's sections. Every section before the
    /// cut must be the engine's whole (path, hunk starts and counts); in the cut section the path must be the engine's, every
    /// hunk but the last must equal the engine's hunk at that index, and the last (partial) hunk must start on the engine's
    /// lines with counts no greater than the engine's. Anything else is refused.
    public static func verifiedTruncated(_ model: DiffModel, paths: [String], hunks: [[HunkSpan]]) -> Bool {
        let n = model.files.count
        guard n > 0, n <= paths.count, n <= hunks.count, model.files.map(\.path) == Array(paths.prefix(n)) else { return false }
        let parsed = ChangesTabModel.spans(model)
        guard Array(parsed.prefix(n - 1)) == Array(hunks.prefix(n - 1)) else { return false }
        let cut = parsed[n - 1], engine = hunks[n - 1]
        guard !cut.isEmpty else { return true }
        guard cut.count <= engine.count, Array(cut.dropLast()) == Array(engine.prefix(cut.count - 1)) else { return false }
        let last = cut[cut.count - 1], reference = engine[cut.count - 1]
        return last.oldStart == reference.oldStart && last.newStart == reference.newStart
            && last.old <= reference.old && last.new <= reference.new && last.shown <= reference.shown
    }

    /// Fix round 1 (M-3): the name Save As… suggests: the gated display title's last component, with every separator, control,
    /// bidi and format character removed (never the agent's raw path); the kind when nothing is left; a leading dot kept off.
    public static func saveName(title: String, kind: WorkRefKind) -> String {
        let last = title.split(separator: "/").last.map(String.init) ?? ""
        var out = String(String.UnicodeScalarView(last.unicodeScalars.filter { s in
            !(s.properties.generalCategory == .control || s.properties.generalCategory == .format || InvisibleMarkers.isHidden(s)
              || s == "/" || s == "\\" || s == ":")
        })).trimmingCharacters(in: .whitespaces)
        if out.isEmpty || out == "." || out == ".." { out = kind.rawValue }
        if out.hasPrefix(".") { out = (kind == .file ? "file" : kind.rawValue) + out }
        return String(out.prefix(120))
    }

    // MARK: Trust and titles

    /// What a block the owner reads says when it held a stored value.
    public static let withheldText = "(withheld: it held a stored secret)"

    /// C6-1 / C1: what `FileBody.effectiveMode` decides on. Owner provenance is only a resource row's (an owner drop the engine
    /// recorded; the resolver already turns share copies into workspace content); anything else — agent, outside, engine, unknown —
    /// decodes out of process (fail closed).
    static func renderProvenance(_ resolved: ResolvedRef) -> Provenance {
        switch resolved.provenance {
        case .owner where resolved.ref.kind == .resource: return .owner
        case .agent, .external: return resolved.provenance
        default: return .agent("workspace")
        }
    }

    /// I3: an ask's title as the owner's lines show it (`Store.ownerShownTitle`: gated, impersonation flagged, `titleHeldText` when
    /// the values are unknown, `FileRequestCard.withheld` when it holds one), prefixed by its ref; nil for any other kind.
    static func askTitle(for ref: WorkRef, store: Store, companyId: String, gate: DisplayGate) -> String? {
        guard ref.kind == .ask, let n = Int(ref.id),
              let ask = try? store.asks(companyId: companyId).first(where: { $0.number == n }) else { return nil }
        let joined = "\(ask.ref) " + Store.ownerShownTitle(ask, knownValues: gate.values)
        // Ruling 55: the joined string is what is shown, so it is what is gated.
        guard let textGate = gate.textGate, gate.values != nil else { return joined }  // (the held-back text, an engine constant)
        return textGate.holdsSecret(joined) ? "\(ask.ref) \(FileRequestCard.withheld)" : joined
    }

    // MARK: Text

    /// Every secret pattern and every form of every stored value replaced (`ContentScan.redact`): what is shown never holds one.
    static func redacted(_ text: String, knownValues: [(name: String, value: String)]) -> String {
        String(decoding: RedactedCopy.make(Data(text.utf8), findings: [], knownValues: knownValues), as: UTF8.self)
    }

    /// Text cut at `maxTextBytes` (whole scalars).
    static func cut(_ text: String) -> String {
        guard text.utf8.count > maxTextBytes else { return text }
        return String(decoding: Data(text.utf8.prefix(maxTextBytes)), as: UTF8.self) + "\u{2026}"
    }

    /// Lines over `maxLineBytes` cut with `…` (design §4.6).
    static func cutLines(_ text: String) -> String {
        guard text.utf8.count > maxLineBytes else { return text }
        return text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            guard line.utf8.count > maxLineBytes else { return String(line) }
            return String(decoding: Data(line.utf8.prefix(maxLineBytes)), as: UTF8.self) + "\u{2026}"
        }.joined(separator: "\n")
    }
}
