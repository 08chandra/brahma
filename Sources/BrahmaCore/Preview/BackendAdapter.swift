import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import BrahmaSafety

/// A backend preview (Plan 4a Task 5): L's web start (`WebAdapter.startServer`: build, server, readiness, loopback-only), then
/// the surface's smoke requests, each once with its own `requestTimeout`, against the preview's own origin: always
/// `http://127.0.0.1:<c.port>`, the engine's port, which L's start verified listens on the loopback only (fix round 1, I1).
/// When the surface's URL names another port (a literal port), no smoke request is sent at all (`ownPortOnly`): the engine
/// runs unsandboxed, and agent-chosen methods, paths and bodies must never reach another local service. A request whose path
/// would leave the origin is never sent, and a redirect is the answer (the helper's `LoopbackHTTP` follows none). Plan S Task
/// S9: all of a start's (or demo's) requests go in one `brahma-helper` call to that port only (`PreviewLoopback`). A request
/// is ok when it got a status, and that status is its `expectStatus`, or below 400 when it has none. The result is `running` with `"<ok>/<n> smoke requests ok"`; the
/// requests run again on every start (so every restart) and for every `demo`.
///
/// URLs, response bodies and errors are agent-controlled text: each result keeps at most `SmokeRequest.bodyKept` characters
/// of the body, and all three are redacted with the context's redactor (withheld when it cannot redact).
///
/// `openapi_path`, when set, is resolved at every start: its real path must be inside the run, and it must be a regular file
/// of at most `openapiMaxBytes`. The engine copies it (read without following a link, checked on the open descriptor) to
/// `EngineLayout.previewOpenAPI(name:)`, the only copy the app reads, scrubbed with the context's redactor; otherwise the
/// message says why and no copy is left. A start that does not end `running` removes any copy an earlier start left.
public struct BackendAdapter: PreviewAdapter {
    /// Each smoke request's own timeout.
    public static let requestTimeout: Duration = .seconds(10)
    /// The largest OpenAPI file copied (2 MB, fix 11; the app's `OpenAPISummary.maxBytes`).
    public static let openapiMaxBytes = 2_097_152
    static let openapiRefusal = "openapi_path must be a regular file of at most 2 MB inside the repo"
    static let openapiWithheld = "openapi_path was not copied: secrets could not be loaded to scrub it"
    static let openapiUnreadable = "openapi_path was not copied: it nests deeper than \(JSONDepth.limit) levels or is not UTF-8 text"
    static let openapiHoldsSecret = "openapi_path was not copied: it holds a stored secret that can't be taken out of it as valid JSON; remove it from the file"
    static let offOrigin = "the smoke path does not stay on the preview's origin"
    static let ownPortOnly = "smoke requests run only against the preview's own port"
    static let foreignPort = "a backend preview must serve on its own port ($PORT)"

    public let deps: PreviewDependencies

    public init(deps: PreviewDependencies) { self.deps = deps }

    public var kind: PreviewKind { .backend }
    public func availability() -> String? { nil }

    /// Through the runner `deps.runner(for: c)` picks (PR-5), telling `c.onSpawn` the server's pid, as the web adapter.
    public func start(_ c: PreviewContext) async -> PreviewUpdate {
        // Task 6 fix round 1 (controller ruling): a URL off the engine's own port fails before L's start runs, so not even its
        // readiness GET (unsandboxed, from the engine) is ever pointed at another local service.
        if !Self.servesOwnPort(c) {
            Self.removeOpenAPICopy(c)
            return PreviewUpdate(status: .failed, message: Self.foreignPort)
        }
        var update = await WebAdapter.startServer(c, deps: deps, onSpawn: c.onSpawn)
        guard update.status == .running, let resolved = update.resolvedURL else {
            Self.removeOpenAPICopy(c)
            return update
        }
        var notes: [String] = []
        if !c.surface.smoke.isEmpty {
            guard let base = Self.origin(resolvedURL: resolved, port: c.port) else {
                notes.append(Self.ownPortOnly)
                if let refusal = await Self.copyOpenAPI(c, helper: deps.helper) { notes.append(refusal) }
                update.message = notes.joined(separator: "; ")
                return update
            }
            let results = await Self.smoke(c, base: base, deps: deps, group: update.process)
            if Task.isCancelled { return PreviewUpdate(status: .stopped, message: nil, process: update.process) }
            update.smokeResults = results
            notes.append(Self.summary(results))
        }
        if let refusal = await Self.copyOpenAPI(c, helper: deps.helper) { notes.append(refusal) }
        update.message = notes.isEmpty ? nil : notes.joined(separator: "; ")
        return update
    }

    public func stop(_ c: PreviewContext, state: PreviewState) async {
        await WebAdapter(deps: deps).stop(c, state: state)
    }

    /// The smoke requests again: ok when every one is, `"<name>: <ok>/<n> smoke requests ok"`. With none, the web adapter's
    /// one GET. Not running: `"<name>: not running"`.
    public func demo(_ c: PreviewContext, state: PreviewState) async -> DemoCapture {
        let name = c.surface.name
        if c.surface.smoke.isEmpty { return await WebAdapter(deps: deps).demo(c, state: state) }
        guard state.status == .running, let resolved = state.resolvedURL else { return DemoCapture(ok: false, line: "\(name): not running") }
        guard let base = Self.origin(resolvedURL: resolved, port: c.port) else {
            return DemoCapture(ok: false, line: "\(name): \(Self.ownPortOnly)")
        }
        let results = await Self.smoke(c, base: base, deps: deps, group: PreviewLoopback.provenGroup(state))
        return DemoCapture(ok: results.allSatisfy(\.ok), line: "\(name): \(Self.summary(results))")
    }

    static func summary(_ results: [SmokeResult]) -> String {
        "\(results.filter(\.ok).count)/\(results.count) smoke requests ok"
    }

    // MARK: Smoke requests

    /// Whether the surface's URL, with `{port}` filled in, names exactly the engine's port (`c.port`). A URL with no port, a
    /// literal port or one that does not parse is off-port (false). A surface without a URL is let through: L's start refuses
    /// it ("a web preview needs run and url") before anything runs.
    static func servesOwnPort(_ c: PreviewContext) -> Bool {
        guard let raw = c.surface.url else { return true }
        let text = raw.replacingOccurrences(of: LoopbackURL.placeholder, with: String(c.port))
        guard let parts = URLComponents(string: text) else { return false }
        return parts.port == c.port
    }

    /// The smoke origin of a started preview: `http://127.0.0.1:<port>`, `port` being the engine's (`c.port`), never one the
    /// agent wrote. Nil (no smoke request is sent) when the resolved URL is not a loopback URL on that same port, or the port
    /// is not one the engine allocates.
    static func origin(resolvedURL: String, port: Int) -> URL? {
        guard let parts = URLComponents(string: resolvedURL), let host = parts.host, LoopbackURL.isLoopback(host: host),
              parts.port == port, (1024...65535).contains(port) else { return nil }
        return URL(string: "http://127.0.0.1:\(port)")
    }

    /// Every request once, in order, in ONE helper call to the preview's own port (Plan S Task S9, `PreviewLoopback`; B4, B6),
    /// only once its listener is proved the preview's own (`group`, the server's process group; Ruling S9-R1: otherwise every
    /// request fails `"refused: …"` and none is sent).
    /// A request whose path would leave the origin is never sent (`offOrigin`, decided here, before the call). A helper error
    /// fails every request that was to be sent with `"unavailable (helper: …)"`: never an empty or ok result. Cancelled before
    /// the call: no request is sent.
    static func smoke(_ c: PreviewContext, base: URL, deps: PreviewDependencies, group: Int32?) async -> [SmokeResult] {
        if Task.isCancelled { return [] }
        let urls = c.surface.smoke.map { request in DeploySmoke.url(base: base, path: request.path).flatMap { $0.user == nil ? $0 : nil } }
        var sent: [(index: Int, url: URL)] = []
        for (i, url) in urls.enumerated() { if let url { sent.append((i, url)) } }
        let requests = sent.map { i, url in
            let r = c.surface.smoke[i]
            return LoopbackRequest(method: r.method, path: PreviewLoopback.target(url), body: r.body, timeoutMs: PreviewLoopback.millis(requestTimeout))
        }
        var answers: [Int: Result<LoopbackResponse, PreviewLoopbackError>] = [:]
        if !requests.isEmpty {
            do {
                let responses = try await PreviewLoopback.send(c, deps: deps, group: group, requests)
                for (k, response) in responses.enumerated() { answers[sent[k].index] = .success(response) }
            } catch {
                for s in sent { answers[s.index] = .failure(error) }
            }
        }
        return c.surface.smoke.enumerated().map { i, request in
            guard let url = urls[i], let answer = answers[i] else {
                return SmokeResult(url: redacted(Store.flat(request.path, max: 200), c.redactor) ?? "", method: request.method, status: nil,
                                   millis: 0, bodyPrefix: "", ok: false, error: offOrigin)
            }
            return result(request, url: url, answer: answer, redactor: c.redactor)
        }
    }

    /// One request's result: ok = `status != nil && (expectStatus.map { $0 == status } ?? status! < 400)`; a helper error is
    /// the request's error (`"unavailable (helper: …)"`), never ok.
    static func result(_ request: SmokeRequest, url: URL, answer: Result<LoopbackResponse, PreviewLoopbackError>, redactor: Redactor?) -> SmokeResult {
        let response: LoopbackResponse
        switch answer {
        case .success(let r): response = r
        case .failure(let error):
            return SmokeResult(url: redacted(url.absoluteString, redactor) ?? "", method: request.method, status: nil, millis: 0, bodyPrefix: "",
                               ok: false, error: redacted(error.description, redactor) ?? "withheld (secrets not loaded)")
        }
        let ok: Bool
        if let status = response.status { ok = request.expectStatus.map { $0 == status } ?? (status < 400) } else { ok = false }
        var error = response.error
        if error == nil, let status = response.status, !ok {
            error = request.expectStatus.map { "expected \($0), got \(status)" } ?? "got \(status)"
        } else if error == nil, response.status == nil {
            error = "no response"
        }
        // Plan O gate fix round 2: gated before it is cut. The helper has cut it already when it is at its limit.
        let body = redacted(response.bodyPrefix, redactor, cutAtEnd: SmokeRequest.mayBeCut(response.bodyPrefix))
        return SmokeResult(url: redacted(url.absoluteString, redactor) ?? "", method: request.method, status: response.status,
                           millis: response.millis, bodyPrefix: String((body ?? "").prefix(SmokeRequest.bodyKept)), ok: ok,
                           error: error.map { redacted($0, redactor) ?? "withheld (secrets not loaded)" })
    }

    /// `text` redacted, or nil when there is no redactor that has loaded (the text is withheld).
    static func redacted(_ text: String, _ redactor: Redactor?, cutAtEnd: Bool = false) -> String? {
        guard let redactor else { return nil }
        if !redactor.hasLoaded, let load = redactor.takeLoader() { load() }
        guard redactor.hasLoaded else { return nil }
        return redactor.applyForReader(text, cutAtEnd: cutAtEnd)
    }

    // MARK: OpenAPI

    /// Copies the surface's OpenAPI file to `EngineLayout.previewOpenAPI(name:)`; the refusal message when it cannot (and then
    /// no copy is left), nil when it was copied or the surface has none.
    ///
    /// The path is resolved and must lie inside the resolved run; it is then a verified file `Place` there (a link on the way
    /// or at it, or anything but a regular file, refuses). Plan S Task S11: the bytes are read by the helper's `stageCopy`
    /// (`.openapi`: regular, one link, at most `openapiMaxBytes`, opened without following a link), whose one readable place
    /// is that file. The run is an engine-made export of the commit under the data home, outside every agent's reach, so the
    /// call's subject is the engine (its places only: the file). The engine reads the quiescent copy (size and SHA-256 as
    /// listed), writes its own (`EngineFiles.replace`, atomic, never through a link) and scrubs it with the context's
    /// redactor (removed when it cannot be).
    static func copyOpenAPI(_ c: PreviewContext, helper: HelperClient) async -> String? {
        let name = c.surface.name
        let logs = ".brahma/preview/logs"
        let copyName = c.layout.previewOpenAPI(name: name).lastPathComponent
        // Whatever an earlier start left goes first, so a refusal or a failure below never leaves an old copy.
        removeOpenAPICopy(c)
        func refuse() -> String {
            removeOpenAPICopy(c)
            return openapiRefusal
        }
        guard let relative = c.surface.openapiPath else { return nil }
        let run = SandboxPath.resolve(c.run.path)
        let real = SandboxPath.resolve(c.run.appending(path: relative).path)
        guard PreviewSurface.isRelativePath(relative), PathBytes.hasPrefix(real, dir: run) else { return refuse() }
        let place: Place
        do { place = try Place.verify(URL(fileURLWithPath: real), kind: .file, under: URL(fileURLWithPath: run, isDirectory: true)) } catch {
            return refuse()
        }
        let args = StageCopyArgs(source: place.resolvedPath, mode: .openapi, ext: "", entry: "openapi.json", remainingQuota: 0)
        let engine = PrincipalSet(companyId: "", members: [.engine], ownerProfile: .sandboxed)
        var data: Data
        do throws(HelperError) {
            let reply: HelperReply<StageCopyResult> = try await helper.run(.stageCopy, args: args, principals: engine,
                                                                           places: HelperTargets(targets: [place]), network: .none)
            defer { reply.finish() }
            guard reply.files.count == 1, let file = reply.files.first, file.name == args.entry, file.size <= openapiMaxBytes else {
                return refuse()
            }
            data = try reply.read(file, limit: openapiMaxBytes)
        } catch {
            return refuse()
        }
        // Plan O gate fix round 2: a JSON document is redacted string by string, so it is still JSON after; the scrub below then
        // finds nothing in it (and is all there is for a file that is not JSON).
        switch redactedJSON(data, redactor: c.redactor) {
        case .notJSON: break
        case .json(let clean): data = clean
        case .unreadable: return openapiUnreadable
        case .refused: return openapiHoldsSecret
        case .notLoaded: return openapiWithheld
        }
        do {
            _ = try EngineFiles.directory(workspace: c.layout.workspace, logs)
            try EngineFiles.replace(data, workspace: c.layout.workspace, dir: logs, name: copyName)
        } catch {
            return refuse()
        }
        // Scrubbed like every engine-kept output; when it cannot be, the copy is gone (`seal` removed it). A redaction that
        // took it over the limit the app accepts removes it too.
        guard CLIAdapter.seal(c.layout.previewOpenAPI(name: name), redactor: c.redactor, cap: .max).kept else { return openapiWithheld }
        do {
            guard let kept = try EngineFiles.read(workspace: c.layout.workspace, dir: logs, name: copyName, limit: openapiMaxBytes + 1),
                  kept.count <= openapiMaxBytes else { return refuse() }
        } catch {
            return refuse()
        }
        return nil
    }

    enum RedactedJSON: Equatable { case notJSON, json(Data), refused, notLoaded, unreadable }

    /// `data`'s JSON with each string and key redacted (`Redactor.applyJSON`); the same bytes when they hold no value. `refused`
    /// when a value can still be read in the result (a number, or a member the parser dropped): nothing is guessed at.
    /// `unreadable`: not decoded at all (`JSONDepth`).
    static func redactedJSON(_ data: Data, redactor: Redactor?) -> RedactedJSON {
        guard JSONDepth.refusal(data) == nil else { return .unreadable }
        let json: JSONValue
        do { json = try JSONDecoder().decode(JSONValue.self, from: data) } catch { return .notJSON }
        guard let redactor else { return .notLoaded }
        if !redactor.hasLoaded, let load = redactor.takeLoader() { load() }
        guard redactor.hasLoaded else { return .notLoaded }
        guard !redactor.holdsNoValue else { return .json(data) }
        func clean(_ d: Data) -> Bool {
            let text = String(decoding: d, as: UTF8.self)
            return redactor.applyForReader(text).hasSameScalars(as: text)
        }
        if clean(data) { return .json(data) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        do {
            let out = try encoder.encode(redactor.applyJSON(json))
            return clean(out) ? .json(out) : .refused
        } catch { return .refused }
    }

    /// Removes the engine's OpenAPI copy of the surface, if any (the entry itself, by descriptor, never through a link).
    static func removeOpenAPICopy(_ c: PreviewContext) {
        try? EngineFiles.remove(workspace: c.layout.workspace, dir: ".brahma/preview/logs",
                                name: c.layout.previewOpenAPI(name: c.surface.name).lastPathComponent)
    }
}
