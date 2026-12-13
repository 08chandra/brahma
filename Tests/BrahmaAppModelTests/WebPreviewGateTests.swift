import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaAppModel

/// Ruling G-R14 (Plan G13b): the live WEB preview reaches WebKit only through the engine's gated path. Every response body,
/// the request URL and the response headers are scanned with the company's gate (the encoded forms it covers included)
/// before WebKit gets a byte; a hit delivers nothing, the pane shows an engine notice and an activity line is recorded.
@MainActor @Suite(.scratch) struct WebPreviewGateTests {
    /// Assembled at run time, as the red-team canary is (no literal value in the repo); matches no secret pattern.
    static let value = "wq" + "7m3k" + "x9vt" + "p2rb8hz"
    static let origin = URL(string: "http://127.0.0.1:47123/")!
    static var gate: DisplayGate { DisplayGate(knownValues: [("WEB_KEY", value)]) }

    /// A transport that answers every request with `status`, `headers` and the body as `chunks`, and records the requests.
    final class FakeTransport: WebPreviewTransport, @unchecked Sendable {
        let status: Int
        let headers: [String: String]
        let chunks: [Data]
        let finalURL: URL?
        private let lock = NSLock()
        private var seen: [URLRequest] = []
        var requests: [URLRequest] { lock.withLock { seen } }

        init(status: Int = 200, headers: [String: String] = ["Content-Type": "text/html; charset=utf-8"], chunks: [Data], finalURL: URL? = nil) {
            self.status = status; self.headers = headers; self.chunks = chunks; self.finalURL = finalURL
        }

        convenience init(_ body: String, contentType: String = "text/html; charset=utf-8") {
            self.init(headers: ["Content-Type": contentType], chunks: [Data(body.utf8)])
        }

        func open(_ request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<Data, any Error>) {
            lock.withLock { seen.append(request) }
            let response = HTTPURLResponse(url: finalURL ?? request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            let chunks = self.chunks
            return (response, AsyncThrowingStream { c in
                for chunk in chunks { c.yield(chunk) }
                c.finish()
            })
        }
    }

    static func request(_ path: String, accept: String? = nil) -> URLRequest {
        let upstream = URL(string: "http://127.0.0.1:47123" + path)!
        var r = URLRequest(url: WebPreviewScheme.gated(upstream)!)
        if let accept { r.setValue(accept, forHTTPHeaderField: "Accept") }
        return r
    }

    static func fetch(_ transport: FakeTransport, _ path: String = "/", accept: String? = nil) async -> WebPreviewOutcome {
        await WebPreviewFetcher(origin: origin, transport: transport).fetch(request(path, accept: accept), gate: gate)
    }

    // MARK: The scheme

    @Test func gatedURLsMapBackOnlyToTheOrigin() throws {
        let gated = try #require(WebPreviewScheme.gated(URL(string: "http://127.0.0.1:47123/a/b?x=1")!))
        #expect(gated.absoluteString == "brahma-http://127.0.0.1:47123/a/b?x=1")
        #expect(WebPreviewScheme.upstream(gated, origin: Self.origin)?.absoluteString == "http://127.0.0.1:47123/a/b?x=1")
        let live = try #require(WebPreviewScheme.gated(URL(string: "https://acme.pages.dev/pricing")!))
        #expect(live.scheme == WebPreviewScheme.https)
        #expect(WebPreviewScheme.upstream(live, origin: URL(string: "https://acme.pages.dev/")!)?.absoluteString == "https://acme.pages.dev/pricing")
        // Another port, host or scheme is not the preview.
        #expect(WebPreviewScheme.upstream(URL(string: "brahma-http://127.0.0.1:1/")!, origin: Self.origin) == nil)
        #expect(WebPreviewScheme.upstream(URL(string: "brahma-http://evil.example:47123/")!, origin: Self.origin) == nil)
        #expect(WebPreviewScheme.upstream(URL(string: "brahma-https://127.0.0.1:47123/")!, origin: Self.origin) == nil)
        #expect(WebPreviewScheme.upstream(URL(string: "http://127.0.0.1:47123/")!, origin: Self.origin) == nil)
        #expect(PreviewNavigationPolicy.allowsGatedWeb(gated, origin: Self.origin))
        #expect(!PreviewNavigationPolicy.allowsGatedWeb(URL(string: "http://127.0.0.1:47123/")!, origin: Self.origin))
    }

    @Test func ruleListLetsOnlyTheGatedOriginThrough() throws {
        let json = try PreviewGuards.gatedRuleList(origin: Self.origin)
        #expect(json.contains("^brahma-http://127\\\\.0\\\\.0\\\\.1:47123/"))
        #expect(!json.contains("^http://"))
    }

    // MARK: Withheld

    @Test func pageWithTheValueInHTMLIsWithheld() async {
        let t = FakeTransport("<!doctype html><html><body><h1>Key \(Self.value)</h1></body></html>")
        #expect(await Self.fetch(t) == .withheld(.storedValue))
    }

    @Test func valueSplitAcrossTwoChunksIsWithheld() async {
        let page = Data(("<html><body>" + String(repeating: "lorem ipsum ", count: 3000) + "<p>Key \(Self.value)</p></body></html>").utf8)
        let at = page.range(of: Data(Self.value.utf8))!.lowerBound
        // Every cut inside the value (and the bytes just around it): the value is never whole in one chunk.
        for cut in (at - 1)...(at + Self.value.utf8.count + 1) {
            let t = FakeTransport(chunks: [page.prefix(upTo: cut), page.suffix(from: cut)])
            #expect(await Self.fetch(t) == .withheld(.storedValue), "cut at \(cut - at)")
        }
        // Many small chunks too (the overlap window carries over more than one boundary).
        let small = stride(from: 0, to: page.count, by: 5).map { page.subdata(in: $0..<min($0 + 5, page.count)) }
        #expect(await Self.fetch(FakeTransport(chunks: small)) == .withheld(.storedValue))
    }

    @Test func scannerCarriesAnOverlapAtLeastTheLongestNeedle() throws {
        let overlap = try #require(StreamGate.overlap(for: Self.gate))
        let longest = EncodedForms.expand([("WEB_KEY", Self.value)]).map { $0.value.utf8.count }.max()!
        #expect(overlap >= longest)
        // A multi-byte character cut by a chunk boundary is decoded whole on the next feed.
        var scanner = WebBodyScanner(gate: Self.gate)
        let text = Data("é Key \(Self.value) é".utf8)
        var hit = false
        for b in text where !hit { hit = scanner.feed(Data([b])) }
        if !hit { hit = scanner.finish() }
        #expect(hit)
    }

    @Test func valueInAFetchedJSONResponseIsWithheld() async {
        let t = FakeTransport("{\"config\":{\"key\":\"\(Self.value)\"}}", contentType: "application/json")
        #expect(await Self.fetch(t, "/api/config.json", accept: "application/json") == .withheld(.storedValue))
        // And an XHR text response.
        let x = FakeTransport("ok \(Self.value)\n", contentType: "text/plain")
        #expect(await Self.fetch(x, "/api/key", accept: "*/*") == .withheld(.storedValue))
    }

    @Test func encodedFormsTheGateCoversAreWithheld() async throws {
        let b64 = Data(("k=" + Self.value).utf8).base64EncodedString()
        #expect(await Self.fetch(FakeTransport("<script>var k = atob('\(b64)')</script>")) == .withheld(.storedValue))
        // Percent forms (a value with characters that get escaped: the alphanumeric one is its own percent form), upper- and
        // lowercase escapes and the form encoding.
        let special = "Zq" + "9!k@4#t" + "/w 8$m"
        let gate = DisplayGate(knownValues: [("WEB_KEY", Self.value), ("WEB_PASS", special)])
        let pct = try #require(special.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
        for form in [pct, EncodedForms.lowercaseEscapes(pct), pct.replacingOccurrences(of: "%20", with: "+")] {
            let t = FakeTransport("<a href=\"/x?k=\(form)\">x</a>")
            #expect(await WebPreviewFetcher(origin: Self.origin, transport: t).fetch(Self.request("/"), gate: gate) == .withheld(.storedValue), "\(form)")
        }
        let hex = Data(Self.value.utf8).map { String(format: "%02x", $0) }.joined()
        #expect(await Self.fetch(FakeTransport("<code>\(hex)</code>")) == .withheld(.storedValue))
    }

    @Test func valueInTheRequestURLOrAResponseHeaderIsWithheld() async {
        let t = FakeTransport("<p>clean</p>")
        #expect(await Self.fetch(t, "/k/\(Self.value)") == .withheld(.storedValue))
        #expect(t.requests.isEmpty, "a request URL holding a value is never sent")
        let h = FakeTransport(headers: ["Content-Type": "text/html", "X-Debug": "key=\(Self.value)"], chunks: [Data("<p>clean</p>".utf8)])
        #expect(await Self.fetch(h) == .withheld(.storedValue))
        let redirect = FakeTransport(chunks: [Data("<p>clean</p>".utf8)], finalURL: URL(string: "http://127.0.0.1:47123/to/\(Self.value)")!)
        #expect(await Self.fetch(redirect) == .withheld(.storedValue))
    }

    @Test func unreadValuesWithholdEveryResponse() async {
        let t = FakeTransport("<p>clean</p>")
        let outcome = await WebPreviewFetcher(origin: Self.origin, transport: t).fetch(Self.request("/"), gate: .unread)
        #expect(outcome == .withheld(.storedValue))
    }

    @Test func anotherOriginIsRefusedAndNeverFetched() async {
        let t = FakeTransport("<p>clean</p>")
        let r = URLRequest(url: URL(string: "brahma-http://evil.example:47123/")!)
        #expect(await WebPreviewFetcher(origin: Self.origin, transport: t).fetch(r, gate: Self.gate) == .refused)
        #expect(t.requests.isEmpty)
        let away = FakeTransport(chunks: [Data("<p>clean</p>".utf8)], finalURL: URL(string: "http://evil.example/")!)
        #expect(await Self.fetch(away) == .refused)
    }

    // MARK: Delivered

    @Test func cleanPageIsDeliveredUnchanged() async throws {
        let html = "<!doctype html><html><head><title>Home</title></head><body><h1>Hello</h1><img src=\"/logo.png\"></body></html>"
        let chunks = [Data(html.utf8).prefix(20), Data(html.utf8).dropFirst(20)].map { Data($0) }
        let t = FakeTransport(headers: ["Content-Type": "text/html; charset=utf-8", "Content-Encoding": "gzip", "Content-Length": "999",
                                        "Cache-Control": "no-store"], chunks: chunks)
        guard case .delivered(let r) = await Self.fetch(t, "/index.html?v=2") else { Issue.record("not delivered"); return }
        #expect(r.body == Data(html.utf8))
        #expect(r.statusCode == 200)
        #expect(r.headers["Content-Type"] == "text/html; charset=utf-8")
        #expect(r.headers["Cache-Control"] == "no-store")
        // The body is the decoded bytes: the transport's encoding and length headers are not passed on as they were.
        #expect(r.headers["Content-Encoding"] == nil)
        #expect(r.headers["Content-Length"] == String(html.utf8.count))
        #expect(t.requests.first?.url?.absoluteString == "http://127.0.0.1:47123/index.html?v=2")
        // A binary body (an image) is delivered byte for byte.
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0xFF, 0xFE, 0x00, 0xC3])
        guard case .delivered(let img) = await Self.fetch(FakeTransport(headers: ["Content-Type": "image/png"], chunks: [png]), "/logo.png")
        else { Issue.record("image not delivered"); return }
        #expect(img.body == png)
    }

    @Test func originAndRefererAreSentAsTheUpstreamOrigin() async {
        let t = FakeTransport("<p>clean</p>")
        var r = Self.request("/api")
        r.setValue("brahma-http://127.0.0.1:47123", forHTTPHeaderField: "Origin")
        r.setValue("brahma-http://127.0.0.1:47123/page", forHTTPHeaderField: "Referer")
        _ = await WebPreviewFetcher(origin: Self.origin, transport: t).fetch(r, gate: Self.gate)
        #expect(t.requests.first?.value(forHTTPHeaderField: "Origin") == "http://127.0.0.1:47123")
        #expect(t.requests.first?.value(forHTTPHeaderField: "Referer") == "http://127.0.0.1:47123/page")
    }

    // MARK: Engine text and the activity line

    @Test func noticeAndLabelAreEngineText() {
        #expect(EngineLabels.webPreviewWithheld == Shown.engine("Preview withheld: the page holds a stored value."))
        #expect(EngineLabels.webPreviewLiveLabel == Shown.engine("Live page — not gated for runtime-built text"))
        #expect(!EngineLabels.webPreviewWithheld.isWithheld && !EngineLabels.webPreviewLiveLabel.isWithheld)
        // The view draws exactly these (a source scan of the app's web preview).
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let view = (try? String(contentsOf: root.appending(path: "Sources/BrahmaApp/Views/Preview/WebPreviewView.swift"), encoding: .utf8)) ?? ""
        #expect(view.contains("EngineLabels.webPreviewWithheld"))
        #expect(view.contains("EngineLabels.webPreviewLiveLabel"))
    }

    /// Ruling G-R14 (3): no gate needle is ever put into the page. The only user script any web view gets is the fixed CSP one,
    /// and the web preview's WebKit configuration loads through the gated scheme handler.
    @Test func noUserScriptCarriesAValue() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let dir = root.appending(path: "Sources/BrahmaApp")
        var scripts: [String] = []
        let files = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        for file in files where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            for line in text.split(separator: "\n") where line.contains("addUserScript(") || line.contains("evaluateJavaScript(")
                || line.contains("callAsyncJavaScript(") {
                scripts.append(file.lastPathComponent + ": " + line.trimmingCharacters(in: .whitespaces))
            }
        }
        #expect(scripts.count == 1 && scripts[0].hasPrefix("WebPreviewView.swift") && scripts[0].contains("source: cspScript"), "\(scripts)")
        let view = try String(contentsOf: dir.appending(path: "Views/Preview/WebPreviewView.swift"), encoding: .utf8)
        #expect(view.contains("setURLSchemeHandler("))
        #expect(!PreviewGuards.cspScript.contains("\\("))
    }

    @Test func aWithheldPageRecordsAnActivityLine() async throws {
        let w = try await WorkWorld.make()
        await w.model.selectCompany(w.company.id)
        try await w.model.recordWebPreviewWithheld(.storedValue)
        let events = try w.store.recentEvents(companyId: w.company.id, limit: 20)
        let line = try #require(events.first { $0.text == WebPreviewFetcher.activityText })
        #expect(line.kind == .preview)
        #expect(line.agentId == nil)
    }
}
