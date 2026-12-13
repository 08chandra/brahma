import Foundation
import BrahmaCore

// Ruling G-R14 (Plan G13b, spec §7.5): the live WEB preview (a surface's page, the LIVE site, a `preview:` ref) reaches WebKit
// only through the engine's path. WebKit loads `brahma-http(s)://<host>[:port]/…` and every load goes to the app's
// `WKURLSchemeHandler`, which hands it to `WebPreviewFetcher`: the request goes upstream, and the request URL, the response
// headers and the whole body are scanned with the company's gate (`DisplayGate.holds`: every form of every stored value
// `EncodedForms` expands, the patterns, the skeleton) before a byte is handed back. A hit delivers nothing: the pane shows
// `EngineLabels.webPreviewWithheld` and an activity line is recorded. No gate needle is ever put into the page.

/// The custom schemes WebKit loads a gated preview under, and the one-to-one map to and from the upstream URL.
public enum WebPreviewScheme {
    /// Stands for `http` (a loopback surface, or a plain-http LIVE site).
    public static let http = "brahma-http"
    /// Stands for `https` (the LIVE site).
    public static let https = "brahma-https"
    public static let all = [http, https]

    /// The URL WebKit loads for the http(s) URL `upstream`: the same host, port, path, query and fragment, the scheme swapped.
    /// Nil for any other scheme.
    public static func gated(_ upstream: URL) -> URL? {
        guard var c = URLComponents(url: upstream, resolvingAgainstBaseURL: false) else { return nil }
        switch c.scheme?.lowercased() {
        case "http": c.scheme = http
        case "https": c.scheme = https
        default: return nil
        }
        return c.url
    }

    /// The upstream URL of a gated URL, only when it names `origin` itself (scheme, host and port, as
    /// `PreviewNavigationPolicy.allowsWeb` reads them): anything else is not this preview, and is never fetched.
    public static func upstream(_ gated: URL, origin: URL) -> URL? {
        guard var c = URLComponents(url: gated, resolvingAgainstBaseURL: false), c.user == nil, c.password == nil else { return nil }
        switch c.scheme?.lowercased() {
        case http: c.scheme = "http"
        case https: c.scheme = "https"
        default: return nil
        }
        guard let url = c.url, PreviewNavigationPolicy.allowsWeb(url, origin: origin) else { return nil }
        return url
    }
}

extension PreviewNavigationPolicy {
    /// Where a gated web preview may navigate: `about:blank`, or a gated URL of its own origin.
    public static func allowsGatedWeb(_ url: URL, origin: URL) -> Bool {
        url.absoluteString == "about:blank" || WebPreviewScheme.upstream(url, origin: origin) != nil
    }
}

extension PreviewGuards {
    /// The content rule list of a gated web preview: as `ruleList(origin:)`, with the origin's prefix under its gated scheme
    /// (`^brahma-http://127\.0\.0\.1:<port>/`). No http(s) load is let through: WebKit never reaches the network itself.
    public static func gatedRuleList(origin: URL) throws -> String {
        let json = try ruleList(origin: origin)
        let scheme = try Self.origin(of: origin).scheme?.lowercased() ?? ""
        let gated = scheme == "https" ? WebPreviewScheme.https : WebPreviewScheme.http
        let plain = "\"^\(scheme)://"
        guard json.contains(plain) else { throw refusal }
        return json.replacingOccurrences(of: plain, with: "\"^\(gated)://")
    }
}

/// A response body scanned as it arrives (spec §6.6.2's rule, over bytes): each window is the previous window's last
/// `StreamGate.overlap(for:)` characters plus the next piece of decoded text, so a value cut by any chunk boundary is seen
/// whole in one window (the overlap is wider than the longest form of any value). A UTF-8 sequence cut by a boundary waits for
/// the rest of its bytes. The skeleton (hidden characters removed) is scanned the same way. Bytes that are not UTF-8 are
/// decoded as U+FFFD, so a value's own bytes inside a binary body are still seen. An unread gate holds everything.
public struct WebBodyScanner {
    let gate: DisplayGate
    let overlap: Int?
    private var pending: [UInt8] = []
    private var carry = ""
    private var skeletonCarry = ""
    /// The whole text, only when the overlap is not known (a gate built from a bare `TextGate`): scanned whole at the end.
    private var whole = ""
    private var hit = false

    public init(gate: DisplayGate) {
        self.gate = gate
        self.overlap = StreamGate.overlap(for: gate)
        hit = !gate.isRead
    }

    /// Scans the next bytes; true once the body seen so far holds a value (or a pattern), and from then on.
    public mutating func feed(_ data: Data) -> Bool {
        guard !hit else { return true }
        pending.append(contentsOf: data)
        let cut = Self.completePrefix(pending)
        guard cut > 0 else { return false }
        let text = String(decoding: pending[0..<cut], as: UTF8.self)
        pending.removeFirst(cut)
        scan(text)
        return hit
    }

    /// Scans what is left (an incomplete UTF-8 tail decoded as U+FFFD); true when the body holds a value.
    public mutating func finish() -> Bool {
        guard !hit else { return true }
        if !pending.isEmpty {
            scan(String(decoding: pending, as: UTF8.self))
            pending = []
        }
        if overlap == nil, !hit { hit = StreamGate.holds(whole, gate: gate) }
        return hit
    }

    private mutating func scan(_ text: String) {
        guard let overlap else { whole += text; return }
        for piece in StreamGate.chunks(text, size: LineGateLimits.chunk) where !hit {
            let window = carry + piece
            if gate.holds(window) { hit = true; return }
            carry = String(window.suffix(overlap))
            let skeleton = skeletonCarry + ValuePieces.compact(piece)
            if skeleton != window, gate.holds(skeleton) { hit = true; return }
            skeletonCarry = String(skeleton.suffix(overlap))
        }
    }

    /// The length of the longest prefix of `bytes` that does not end inside a UTF-8 sequence.
    static func completePrefix(_ bytes: [UInt8]) -> Int {
        let n = bytes.count
        var i = 1
        while i <= min(3, n) {
            let b = bytes[n - i]
            if b & 0xC0 == 0x80 { i += 1; continue }        // a continuation byte: look further back
            let needs = b >= 0xF0 ? 4 : b >= 0xE0 ? 3 : b >= 0xC0 ? 2 : 1
            return needs > i ? n - i : n
        }
        return n
    }
}

/// A response WebKit may be handed: the upstream status, its headers (the transport's encoding and length headers replaced by
/// the decoded body's length) and the body, byte for byte as the upstream sent it once decoded.
public struct WebPreviewResponse: Sendable, Equatable {
    public let statusCode: Int
    public let headers: [String: String]
    public let body: Data
}

/// Why a gated response was not delivered (the pane shows an engine notice; an activity line is recorded).
public enum WebPreviewWithheld: Sendable, Equatable {
    /// The request URL, a response header or the body holds a stored value or a secret pattern, or the values can't be read.
    case storedValue
    /// The body is longer than `WebPreviewFetcher.maxBody`: it can't be checked, so it isn't shown.
    case tooLarge
}

public enum WebPreviewOutcome: Sendable, Equatable {
    case delivered(WebPreviewResponse)
    case withheld(WebPreviewWithheld)
    /// Not this preview's origin (a cross-origin redirect included): nothing is fetched or delivered.
    case refused
    /// The upstream could not be reached or broke off.
    case failed
}

/// Opens one upstream request: its response head, then its body as it arrives. The app's is `URLSessionWebPreviewTransport`.
public protocol WebPreviewTransport: Sendable {
    func open(_ request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, any Error>)
}

/// The engine's path for one load of a gated web preview (Ruling G-R14).
public struct WebPreviewFetcher: Sendable {
    /// The activity line a withheld page records (engine words only: no path, host or page text).
    public static let activityText = "Preview withheld: a page response held a stored value, so nothing from it was shown."
    public static let tooLargeActivityText = "Preview withheld: a page response was too large to check, so it was not shown."
    /// The largest body checked and delivered.
    public static let maxBody = 64 << 20
    /// Upstream headers not passed on: the body is handed over decoded and whole, and cookies are the transport's.
    static let droppedHeaders: Set<String> = ["content-encoding", "content-length", "transfer-encoding", "connection", "keep-alive",
                                              "set-cookie", "set-cookie2"]

    public let origin: URL
    public let transport: any WebPreviewTransport

    public init(origin: URL, transport: any WebPreviewTransport) {
        self.origin = origin
        self.transport = transport
    }

    public func fetch(_ request: URLRequest, gate: DisplayGate) async -> WebPreviewOutcome {
        guard gate.isRead else { return .withheld(.storedValue) }
        guard let gated = request.url, let upstream = WebPreviewScheme.upstream(gated, origin: origin) else { return .refused }
        // The request URL first: one holding a value is never sent.
        guard !Self.holds(url: gated, gate), !Self.holds(url: upstream, gate) else { return .withheld(.storedValue) }

        var up = URLRequest(url: upstream, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        up.httpMethod = request.httpMethod
        up.httpBody = request.httpBody
        for (name, value) in request.allHTTPHeaderFields ?? [:] {
            switch name.lowercased() {
            case "host", "content-length": continue
            case "origin", "referer":
                // WebKit names the gated scheme; the upstream sees its own origin.
                guard let u = URL(string: value), let mapped = WebPreviewScheme.upstream(u, origin: origin) else { continue }
                var text = mapped.absoluteString
                if name.lowercased() == "origin", PathBytes.hasTrailingSlash(text) { text.removeLast() }
                up.setValue(text, forHTTPHeaderField: name)
            default: up.setValue(value, forHTTPHeaderField: name)
            }
        }

        let response: HTTPURLResponse
        let stream: AsyncThrowingStream<Data, any Error>
        do { (response, stream) = try await transport.open(up) } catch { return .failed }
        if let final = response.url {
            guard PreviewNavigationPolicy.allowsWeb(final, origin: origin) else { return .refused }
            if Self.holds(url: final, gate) { return .withheld(.storedValue) }
        }
        var headers: [String: String] = [:]
        for (k, v) in response.allHeaderFields {
            guard let name = k as? String else { continue }
            headers[name] = "\(v)"
        }
        let head = headers.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n")
        if gate.holds(head) { return .withheld(.storedValue) }

        var scanner = WebBodyScanner(gate: gate)
        var body = Data()
        do {
            for try await chunk in stream {
                body.append(chunk)
                if body.count > Self.maxBody { return .withheld(.tooLarge) }
                if scanner.feed(chunk) { return .withheld(.storedValue) }
            }
        } catch {
            return .failed
        }
        // Final fix wave 2: a cancelled load ends the stream early; what arrived is never delivered.
        if Task.isCancelled { return .failed }
        if scanner.finish() { return .withheld(.storedValue) }
        // Final fix wave (should-fix 7): an HTML body is scanned once more as the page draws its static text: tags and comments
        // removed (a value split by `<b>`), character references decoded (`&#65;`, `&#x41;`, `&shy;`). Final fix wave 2: by a
        // linear scan that stops when the load is cancelled (`HTMLStaticText`), and once more with the references decoded but
        // the tags kept (a value written as references in an attribute).
        let type = headers.first { $0.key.lowercased() == "content-type" }?.value.lowercased() ?? ""
        if type.contains("html") {
            let bytes = [UInt8](body)
            do {
                if StreamGate.holds(String(decoding: try HTMLStaticText.text(bytes), as: UTF8.self), gate: gate) {
                    return .withheld(.storedValue)
                }
                if bytes.contains(UInt8(ascii: "&")),
                   StreamGate.holds(String(decoding: try HTMLStaticText.decoded(bytes), as: UTF8.self), gate: gate) {
                    return .withheld(.storedValue)
                }
            } catch {
                return .failed
            }
        }
        var delivered = headers.filter { !Self.droppedHeaders.contains($0.key.lowercased()) }
        delivered["Content-Length"] = String(body.count)
        return .delivered(WebPreviewResponse(statusCode: response.statusCode, headers: delivered, body: body))
    }

    /// The named references decoded besides the numeric ones (the common ones; the full table is a residual, spec §10.1).
    static let namedReferences: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}", "shy": "\u{00AD}",
        "zwj": "\u{200D}", "zwnj": "\u{200C}", "lrm": "\u{200E}", "rlm": "\u{200F}", "colon": ":", "sol": "/", "period": ".",
        "lowbar": "_", "hyphen": "-", "dash": "-", "equals": "=", "plus": "+", "comma": ",",
    ]

    /// An HTML text's static characters as drawn: comments and tags removed, then character references decoded
    /// (`HTMLStaticText`). Throws `CancellationError` when the load is cancelled.
    static func htmlText(_ html: String) throws -> String {
        String(decoding: try HTMLStaticText.text(Array(html.utf8)), as: UTF8.self)
    }

    /// An HTML text with only its character references decoded (tags and attributes kept), so a value written as references
    /// inside an attribute (`value=`, `alt=`, `title=`) is seen too. Throws `CancellationError` when the load is cancelled.
    static func decodedText(_ html: String) throws -> String {
        String(decoding: try HTMLStaticText.decoded(Array(html.utf8)), as: UTF8.self)
    }

    /// A URL as written and percent-decoded.
    static func holds(url: URL, _ gate: DisplayGate) -> Bool {
        let s = url.absoluteString
        return gate.holds(s) || gate.holds(s.removingPercentEncoding ?? s)
    }
}

/// The app's transport: one ephemeral `URLSession` per web view (no disk cache, cookies kept only for that view), the body
/// handed on in the chunks the session delivers. A redirect is followed only within the origin; any other is not followed
/// (the redirect response itself is returned, and checked like any other).
public final class URLSessionWebPreviewTransport: WebPreviewTransport, @unchecked Sendable {
    let origin: URL
    let session: URLSession

    public init(origin: URL) {
        self.origin = origin
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpShouldSetCookies = true
        config.timeoutIntervalForRequest = 30
        session = URLSession(configuration: config)
    }

    deinit { session.invalidateAndCancel() }

    public func open(_ request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, any Error>) {
        let (stream, continuation) = AsyncThrowingStream<Data, any Error>.makeStream()
        let task = session.dataTask(with: request)
        let delegate = Delegate(origin: origin, continuation: continuation)
        task.delegate = delegate
        continuation.onTermination = { _ in task.cancel() }
        let response = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<HTTPURLResponse, any Error>) in
                delegate.setHead(c)
                task.resume()
            }
        } onCancel: { task.cancel() }
        return (response, stream)
    }

    final class Delegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let origin: URL
        let continuation: AsyncThrowingStream<Data, any Error>.Continuation
        private let lock = NSLock()
        private var head: CheckedContinuation<HTTPURLResponse, any Error>?

        init(origin: URL, continuation: AsyncThrowingStream<Data, any Error>.Continuation) {
            self.origin = origin
            self.continuation = continuation
        }

        func setHead(_ c: CheckedContinuation<HTTPURLResponse, any Error>) { lock.withLock { head = c } }
        private func takeHead() -> CheckedContinuation<HTTPURLResponse, any Error>? { lock.withLock { defer { head = nil }; return head } }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
            guard let http = response as? HTTPURLResponse else {
                takeHead()?.resume(throwing: URLError(.badServerResponse))
                completionHandler(.cancel)
                return
            }
            takeHead()?.resume(returning: http)
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) { continuation.yield(data) }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            guard let url = request.url, PreviewNavigationPolicy.allowsWeb(url, origin: origin) else { completionHandler(nil); return }
            completionHandler(request)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            if let error {
                takeHead()?.resume(throwing: error)
                continuation.finish(throwing: error)
            } else {
                takeHead()?.resume(throwing: URLError(.badServerResponse))
                continuation.finish()
            }
        }
    }
}

extension EngineLabels {
    /// Ruling G-R14: what the WEB preview shows in place of a page whose response held a stored value.
    public static let webPreviewWithheld: Shown = .engine("Preview withheld: the page holds a stored value.")
    /// Ruling G-R14: what it shows when a response is too large to check.
    public static let webPreviewTooLarge: Shown = .engine("Preview withheld: the page is too large to check.")
    /// Ruling G-R14 (4): the residual, drawn on the WEB tab whenever it shows a page: text the page's scripts build at run time
    /// from parts that are each clean is not seen by the gate.
    public static let webPreviewLiveLabel: Shown = .engine("Live page — not gated for runtime-built text")
}

extension AppModel {
    /// Ruling G-R14: records that the selected company's web preview withheld a response (an engine line, kind `preview`).
    public func recordWebPreviewWithheld(_ reason: WebPreviewWithheld) async throws {
        guard let companyId = selectedCompanyId else { return }
        let text = reason == .tooLarge ? WebPreviewFetcher.tooLargeActivityText : WebPreviewFetcher.activityText
        let store = self.store
        try await Task.detached {
            try store.appendEvent(ActivityEvent(companyId: companyId, agentId: nil, turnId: nil, kind: .preview, text: text,
                                                createdAt: Store.now()))
        }.value
    }
}
