import Foundation
import BrahmaCore

/// The artifacts tab's model-side actions (Plan 4a Task 8b), and the backend OpenAPI parse the bodies wait on.
extension AppModel {
    public static let artifactDeletedTitle = "ARTIFACT DELETED"
    public static let artifactDeletedNotice = "This artifact was deleted"

    /// Plan G4 (H4): what the ARTIFACTS tab renders its body for: the artifact and the company's gate token, so a value
    /// stored, replaced or removed renders it again. (The memo itself is also keyed by the entry's SHA-256, read at render.)
    public func artifactBodyKey(_ a: Artifact) -> ArtifactBodyKey {
        ArtifactBodyKey(artifactId: a.id, gate: displayGate(for: a.companyId).fingerprint)
    }

    /// G fix round 1 (S3): whether a body rendered for `key` may be drawn for `a` now: the whole key must be the current one
    /// (the same artifact and the company's gate now). A body made under an older gate is never drawn; the tab shows progress
    /// until the render for the current key lands.
    public func artifactBodyIsCurrent(_ key: ArtifactBodyKey, for a: Artifact) -> Bool {
        key == artifactBodyKey(a)
    }

    /// Plan G4 (H4): THE body of the ARTIFACTS tab: the `AR-<n>` ref's render (`RefBodies`' `.artifact`: the entry through
    /// `Store.gatedBytes`, a web artifact's folder staged file by file through it) into a per-open confined copy under
    /// `renderScratch` (`open-artifact-*`). No workspace URL reaches a view. One body is kept, by `artifactBodyKey`; a new one
    /// removes the last one's copy. Unread values, a missing owner or any refusal: `.unavailable` with the engine's words.
    public func artifactBody(_ a: Artifact) async -> RefBody {
        let gate = await freshDisplayGate(for: a.companyId)
        // G fix round 1: the entry's digest, read now (nil when it can't be read: no memo hit, the render says why).
        let digestStore = self.store
        let digest = await Task.detached { Self.entryDigest(a, store: digestStore) }.value
        let key = ArtifactMemoKey(artifactId: a.id, gate: gate.fingerprint, entrySHA256: digest)
        if digest != nil, let memo = artifactBodyMemo, memo.key == key { return memo.body }
        func unavailable(_ text: String) -> RefBody {
            RefBody(header: RefHeader(title: "", subtitle: "", chips: [], actions: []), content: .unavailable(text))
        }
        guard gate.isRead else { return unavailable(RefBodies.withheldText) }
        artifactBodyGeneration += 1
        let generation = artifactBodyGeneration
        let store = self.store, companyId = a.companyId, number = a.number
        let body: RefBody
        do {
            let ctx = try await renderContext(companyId: companyId, scratchPrefix: Self.artifactScratchPrefix)
            let resolved = try await Task.detached { try store.resolveRef(WorkRef(kind: .artifact, id: String(number)), for: .owner, companyId: companyId) }.value
            body = try await RefBodies.body(for: resolved, store: store, companyId: companyId, context: ctx, via: nil)
        } catch {
            body = unavailable(RefBodies.unavailableText)
        }
        // A later request (another artifact, a new gate) wins; this one's copy is left for the next clean.
        guard generation == artifactBodyGeneration else { return body }
        if let old = artifactBodyMemo?.body, case .file(let fb, _) = old.content, fb.root.path.hasPrefix(renderScratch.path) {
            try? FileManager.default.removeItem(at: fb.root)
        }
        artifactBodyMemo = (key, body)
        return body
    }

    /// The SHA-256 of `a`'s entry file as it is now (read through `SafeFS`: no link followed), or nil. Only a memo key: nothing
    /// read here is shown.
    nonisolated static func entryDigest(_ a: Artifact, store: Store) -> String? {
        guard let company = try? store.company(id: a.companyId),
              let fs = try? SafeFS(workspace: URL(fileURLWithPath: company.workspacePath, isDirectory: true), ownHandle: nil),
              let data = try? fs.open(workspacePath: "\(a.storedPath)/\(a.entryFile)", maxBytes: ArtifactPolicy.maxFileBytes).readAll()
        else { return nil }
        return SHA256.hex(data)
    }

    /// Where the tab's copies go under `renderScratch` (removed with the rest at launch).
    nonisolated static let artifactScratchPrefix = "open-artifact"

    /// Shows this artifact in the ARTIFACTS tab. An owner's pick supersedes any lookup still running (`openArtifact`).
    public func selectArtifact(_ a: Artifact) {
        selectedArtifactId = a.id
        selectedPreviewTab = PreviewTabID.artifacts
        artifactNotice = nil
        artifactSelectionGeneration += 1
    }

    /// `artifact:AR-n`: the artifact among the newest ones the snapshot holds (when that snapshot is this company's), else
    /// looked up in the Store (detached, with the company's workspace read in the same task) and pinned so the tab can show one
    /// older than the snapshot's list. "No artifact AR-n" only when the company has none by that number. A result that lands
    /// after the owner picked something else, or after a later `artifact:AR-n` request, is dropped.
    public func openArtifact(number: Int) async {
        select(.missionControl)
        guard let companyId = selectedCompanyId else { return }
        if let a = snapshot.preview.artifacts.first(where: { $0.number == number && $0.companyId == companyId }) {
            selectArtifact(a)
            return
        }
        // This request is the latest: an older lookup still running loses to it, and a newer one will win over it.
        artifactSelectionGeneration += 1
        let generation = artifactSelectionGeneration
        let store = self.store
        do {
            let found = try await Task.detached { () -> PinnedArtifact? in
                try store.artifact(companyId: companyId, number: number).map { PinnedArtifact(artifact: $0) }
            }.value
            applyLookup(found, number: number, companyId: companyId, generation: generation)
        } catch {
            report(error)
        }
    }

    /// The second half of `openArtifact`: pins and selects what the lookup found, unless the company changed or the owner
    /// selected another artifact while it ran (`generation`).
    func applyLookup(_ found: PinnedArtifact?, number: Int, companyId: String, generation: Int) {
        guard companyId == selectedCompanyId, generation == artifactSelectionGeneration else { return }
        guard let found else {
            errorMessage = "No artifact AR-\(number)"
            return
        }
        pinnedArtifact = found
        selectArtifact(found.artifact)
    }

    /// After each snapshot refresh: a pinned artifact deleted outside the app (the CLI) is unpinned and the tab says so beside its
    /// list (`artifactNotice`; the body falls back to the newest artifact, list and picker still present), rather than keeping a
    /// body over a missing path. One indexed read, only while something is pinned.
    func checkPinnedArtifact() async {
        guard let pinned = pinnedArtifact, let companyId = selectedCompanyId else { return }
        let store = self.store
        let (number, id) = (pinned.artifact.number, pinned.artifact.id)
        let lookup = Task.detached { try store.artifact(companyId: companyId, number: number) != nil }
        guard let stillThere = try? await lookup.value, !stillThere,
              pinnedArtifact?.artifact.id == id, companyId == selectedCompanyId else { return }
        pinnedArtifact = nil
        if selectedArtifactId == id {
            selectedArtifactId = nil
            artifactNotice = Self.artifactDeletedNotice
        }
        phoneFrameOverride[id] = nil
        scriptEnabledArtifacts.remove(id)
    }

    /// Owner only: removes the artifact's row, memory doc and copy (`Store.deleteArtifact`). The selection and the phone-frame
    /// choice go only once the delete went through; a refusal leaves them as they were.
    public func deleteArtifact(_ a: Artifact) async {
        let deleted = await ownerWrite("delete the artifact") { store in
            try store.deleteArtifact(id: a.id, by: .owner)
            return true
        }
        guard deleted == true else { return }
        if selectedArtifactId == a.id { selectedArtifactId = nil }
        if pinnedArtifact?.artifact.id == a.id { pinnedArtifact = nil }
        // Plan G4: the tab's confined copy of it goes too.
        if let memo = artifactBodyMemo, memo.key.artifactId == a.id {
            if case .file(let fb, _) = memo.body.content, fb.root.path.hasPrefix(renderScratch.path) { try? FileManager.default.removeItem(at: fb.root) }
            artifactBodyMemo = nil
        }
        artifactNotice = nil
        phoneFrameOverride[a.id] = nil
        scriptEnabledArtifacts.remove(a.id)
    }

    /// Whether a video artifact sits in the phone frame: the owner's override for it, else what `VideoLayout` detected.
    public func phoneFrame(for artifactId: String, detected: VideoLayout) -> Bool {
        phoneFrameOverride[artifactId] ?? (detected == .phone)
    }

    /// The owner's "PHONE FRAME" toggle for one artifact (kept until the company changes).
    public func setPhoneFrame(_ on: Bool, artifactId: String) { phoneFrameOverride[artifactId] = on }

    // MARK: Scripts (final review C1)

    /// Whether this artifact's page may run scripts (`ArtifactScripts.enabled`, with the owner's choice for it). The web view
    /// still runs them only once WebRTC is verified off.
    public func artifactScriptsEnabled(_ a: Artifact) -> Bool {
        ArtifactScripts.enabled(kind: a.kind, provenance: a.provenance, tainted: a.tainted, ownerEnabled: scriptEnabledArtifacts.contains(a.id))
    }

    /// Whether the header shows "Enable scripts for this artifact": an agent's, an outside or a tainted HTML artifact.
    public func artifactScriptsNeedOwner(_ a: Artifact) -> Bool {
        ArtifactScripts.ownerMustEnable(kind: a.kind, provenance: a.provenance, tainted: a.tainted)
    }

    /// The owner's choice for one artifact's scripts (kept until the company changes or the artifact is deleted). Only for
    /// artifacts whose scripts are off by default; the owner's own HTML needs none.
    public func setArtifactScripts(_ on: Bool, artifact a: Artifact) {
        guard artifactScriptsNeedOwner(a) else { return }
        if on { scriptEnabledArtifacts.insert(a.id) } else { scriptEnabledArtifacts.remove(a.id) }
    }

    // MARK: OpenAPI (the one parser the model runs)

    /// The production parser: the engine's copy read through `PreviewLog.openAPICopy` (the hardened walk, ≤ `OpenAPISummary.maxBytes`)
    /// and summarised, under `RendererCaps.parse`'s timeout. Nil when there is no readable OpenAPI document.
    static let defaultOpenAPIParser: @Sendable (OpenAPICopy) async throws -> [OpenAPIOperation]? = { copy in
        try await RendererCaps.parse {
            PreviewLog.openAPICopy(copy.layout, name: copy.name, maxBytes: OpenAPISummary.maxBytes).flatMap(OpenAPISummary.parse)
        }
    }

    /// Parses the engine's OpenAPI copy of every running backend whose copy the cache has not seen (keyed by path, commit and
    /// start), and drops the entries of surfaces no longer serving one. Called after each snapshot refresh. A timeout shows as
    /// `.timedOut`; nothing readable as OpenAPI (or any other failure) as `.unreadable`.
    func refreshOpenAPI() {
        let p = snapshot.preview
        openAPICache = openAPICache.filter { p.openAPICopies[$0.key] != nil }
        for (sid, copy) in p.openAPICopies {
            let state = p.states[sid]
            let key = OpenAPIKey(path: copy.url.path, commit: state?.commit, startedAt: state?.startedAt)
            if openAPICache[sid]?.key == key { continue }
            openAPICache[sid] = OpenAPICacheEntry(key: key, result: .loading)
            let companyId = selectedCompanyId
            let parse = openAPIParser
            Task { [weak self] in
                let result: PreviewOpenAPI
                do {
                    result = try await parse(copy).map(PreviewOpenAPI.operations) ?? .unreadable
                } catch RendererError.timedOut {
                    result = .timedOut
                } catch {
                    result = .unreadable
                }
                guard let self, self.selectedCompanyId == companyId, self.openAPICache[sid]?.key == key else { return }
                self.openAPICache[sid]?.result = result
            }
        }
    }

    /// The preview snapshot as the bodies read it: the parsed OpenAPI results laid over it, and a pinned older artifact added
    /// to the list when the snapshot's newest ones do not hold it.
    var previewForBodies: PreviewSnapshot {
        var p = snapshot.preview
        for (sid, entry) in openAPICache { p.openAPI[sid] = entry.result }
        if let pinned = pinnedArtifact, !p.artifacts.contains(where: { $0.id == pinned.artifact.id }) {
            p.artifacts.append(pinned.artifact)
        }
        return p
    }
}

/// An artifact older than the snapshot's newest ones, looked up by number (its body is `AppModel.artifactBody`'s, Plan G4).
struct PinnedArtifact: Equatable, Sendable {
    var artifact: Artifact
}

/// Plan G4: the ARTIFACTS tab body's memo key (`AppModel.artifactBodyKey`).
public struct ArtifactBodyKey: Hashable, Sendable {
    public var artifactId: String // not drawn
    /// The company's `DisplayGate.fingerprint` (an opaque token).
    public var gate: String // not drawn
}

/// The memo of the tab's one body (`AppModel.artifactBodyMemo`): the view's key and the entry's SHA-256 read at render.
struct ArtifactMemoKey: Hashable, Sendable {
    var artifactId: String
    var gate: String
    var entrySHA256: String?
}

struct OpenAPIKey: Hashable, Sendable {
    var path: String
    var commit: String?
    var startedAt: Date?
}

struct OpenAPICacheEntry: Equatable, Sendable {
    var key: OpenAPIKey
    var result: PreviewOpenAPI
}
