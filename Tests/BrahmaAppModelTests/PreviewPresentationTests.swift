import Foundation
import Testing
import BrahmaCore
@testable import BrahmaAppModel

@MainActor @Suite(.scratch) struct PreviewPresentationTests {
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    static func surface(_ id: String, _ name: String, position: Int, setBy: String = "a1") -> PreviewSurface {
        PreviewSurface(id: id, companyId: "c", name: name, position: position, build: nil, run: "npm start",
                       url: "http://127.0.0.1:{port}/", smoke: [], setById: setBy, createdAt: t0, updatedAt: t0)
    }

    static func state(_ id: String, _ status: PreviewStatus, commit: String? = "abcdef1234567", url: String? = nil,
                      message: String? = nil, log: String? = nil) -> PreviewState {
        PreviewState(surfaceId: id, companyId: "c", status: status, commit: commit, resolvedURL: url, message: message, logPath: log,
                     updatedAt: t0)
    }

    static func snap(_ pairs: [(PreviewSurface, PreviewState?)], live: URL? = nil) -> PreviewSnapshot {
        var p = PreviewSnapshot.empty
        p.surfaces = pairs.map(\.0)
        for (s, st) in pairs { if let st { p.states[s.id] = st } }
        p.live = live
        p.liveRef = live == nil ? nil : "R-3"
        p.setBy = Dictionary(uniqueKeysWithValues: pairs.map { ($0.0.id, "devops-1") })
        return p
    }

    @Test func tabsOrderAndLiveTab() {
        let p = Self.snap([(Self.surface("s2", "api", position: 1), Self.state("s2", .building)),
                           (Self.surface("s1", "web", position: 0), Self.state("s1", .running, url: "http://127.0.0.1:47100/"))],
                          live: URL(string: "https://acme.pages.dev")!)
        let tabs = PreviewTabs.make(p)
        #expect(tabs.map(\.title) == ["WEB", "API", "LIVE"])
        #expect(tabs.map(\.tone) == [.good, .busy, .good])
        #expect(tabs.last?.id.raw == "live")
        #expect(PreviewTabs.defaultSelection(tabs) == "surface:s1")
        let noGood = PreviewTabs.make(Self.snap([(Self.surface("s2", "api", position: 1), Self.state("s2", .failed))],
                                                live: URL(string: "https://acme.pages.dev")!))
        #expect(PreviewTabs.defaultSelection(noGood) == "live")
        let onlyIdle = PreviewTabs.make(Self.snap([(Self.surface("s2", "api", position: 1), nil)]))
        #expect(onlyIdle.map(\.tone) == [.idle])
        #expect(PreviewTabs.defaultSelection(onlyIdle) == "surface:s2")
        #expect(PreviewTabs.defaultSelection([]) == nil)
    }

    @Test func tabIdsAreNamespaced() {
        #expect(PreviewTabID.surface("x1") == "surface:x1")
        #expect(PreviewTabID.surfaceId("surface:x1") == "x1")
        #expect(PreviewTabID.surfaceId("live") == nil)
        #expect(PreviewTabID.surfaceId("artifacts") == nil)
        #expect(PreviewTabID.live == "live" && PreviewTabID.artifacts == "artifacts" && PreviewTabID.ref == "ref")
        let p = Self.snap([(Self.surface("s1", "web", position: 0), Self.state("s1", .running, url: "http://127.0.0.1:47100/"))])
        let tabs = PreviewTabs.make(p)
        #expect(tabs.map(\.id.raw) == ["surface:s1"])
        #expect(PreviewTabs.resolve("ref", tabs) == "surface:s1")
        #expect(PreviewTabs.resolve("surface:gone", tabs) == "surface:s1")
        #expect(PreviewTabs.resolve("surface:s1", tabs) == "surface:s1")
        #expect(SelectTarget("preview:web") == .preview(name: "web"))
        #expect(SelectTarget("preview:live") == .preview(name: "live"))
    }

    @Test func bodiesPerStatus() {
        let log = URL(fileURLWithPath: "/tmp/x.log")
        let lines = (1...50).map { "line \($0)" }
        let tail: (URL) -> [String] = { _ in lines }
        let empty = PreviewBodies.body(for: nil, snapshot: .empty, logTail: tail, gate: Clean.gate)
        #expect(empty == .empty("No preview yet. When DevOps sets a preview command, the product appears here."))

        func body(_ st: PreviewState) -> PreviewBody {
            PreviewBodies.body(for: "surface:s1", snapshot: Self.snap([(Self.surface("s1", "web", position: 0), st)]), logTail: tail, gate: Clean.gate)
        }
        #expect(body(Self.state("s1", .building, message: "npm run build", log: log.path))
                == .status(title: "BUILDING WEB AT abcdef1", detail: "npm run build", logTail: Clean.plain(Array(lines.suffix(40)))))
        #expect(body(Self.state("s1", .starting, log: log.path))
                == .status(title: "BUILDING WEB AT abcdef1", detail: nil, logTail: Clean.plain(Array(lines.suffix(40)))))
        #expect(body(Self.state("s1", .failed, message: "exit 1", log: log.path))
                == .status(title: "WEB FAILED", detail: "exit 1", logTail: Clean.plain(Array(lines.suffix(40)))))
        #expect(body(Self.state("s1", .stopped, message: "stopped by the owner", log: log.path))
                == .status(title: "WEB STOPPED", detail: "stopped by the owner", logTail: []))
        #expect(body(Self.state("s1", .idle)) == .status(title: "WEB STOPPED", detail: nil, logTail: []))
    }

    @Test func webBodyCarriesBuiltBy() {
        let live = URL(string: "https://acme.pages.dev")!
        let p = Self.snap([(Self.surface("s1", "web", position: 0), Self.state("s1", .running, url: "http://127.0.0.1:47100/"))], live: live)
        let url = URL(string: "http://127.0.0.1:47100/")!
        #expect(PreviewBodies.body(for: "surface:s1", snapshot: p, logTail: { _ in [] }, gate: Clean.gate)
                == .web(url: url, origin: url, builtBy: "@devops-1"))
        #expect(PreviewBodies.body(for: "live", snapshot: p, logTail: { _ in [] }, gate: Clean.gate) == .web(url: live, origin: live, builtBy: "R-3"))
        // An unknown id is no selection: the default tab's body.
        #expect(PreviewBodies.body(for: "artifacts", snapshot: p, logTail: { _ in [] }, gate: Clean.gate) == .web(url: url, origin: url, builtBy: "@devops-1"))
    }

    @Test func navigationPolicy() {
        let origin = URL(string: "http://127.0.0.1:47100/")!
        #expect(PreviewNavigationPolicy.allowsWeb(URL(string: "http://127.0.0.1:47100/a")!, origin: origin))
        #expect(!PreviewNavigationPolicy.allowsWeb(URL(string: "http://127.0.0.1:47101/a")!, origin: origin))
        #expect(!PreviewNavigationPolicy.allowsWeb(URL(string: "http://evil.com")!, origin: origin))
        #expect(!PreviewNavigationPolicy.allowsWeb(URL(string: "file:///etc/passwd")!, origin: origin))
        #expect(PreviewNavigationPolicy.allowsWeb(URL(string: "about:blank")!, origin: origin))
        let live = URL(string: "https://acme.pages.dev")!
        #expect(PreviewNavigationPolicy.allowsWeb(URL(string: "https://acme.pages.dev/x")!, origin: live))
        #expect(PreviewNavigationPolicy.allowsWeb(URL(string: "https://acme.pages.dev:443/x")!, origin: live))
        #expect(!PreviewNavigationPolicy.allowsWeb(URL(string: "https://evil.pages.dev")!, origin: live))
        #expect(!PreviewNavigationPolicy.allowsWeb(URL(string: "http://acme.pages.dev/x")!, origin: live))
    }
}

// MARK: Plan G3 (H1–H3): tails, smoke rows, operations and demo output are gated

extension PreviewPresentationTests {
    static let g3Value = "abcdef" + "123456"
    static let g3Gate = DisplayGate(knownValues: [("K", g3Value)])

    static func g3Body(_ s: PreviewSurface, _ st: PreviewState, tail: [String], openAPI: [String: PreviewOpenAPI] = [:]) -> PreviewBody {
        PreviewBodies.body(for: "surface:\(s.id)", snapshot: ArtifactPresentationTests.snap([(s, st)], openAPI: openAPI),
                           logTail: { _ in tail }, gate: g3Gate)
    }

    @Test func statusTailIsGated() {
        let web = ArtifactPresentationTests.surface("s1", "web", position: 0)
        let body = Self.g3Body(web, ArtifactPresentationTests.state("s1", .failed, message: "exit 1", log: "/tmp/x.log"),
                               tail: ["building", "token \(Self.g3Value)", "done"])
        guard case .status(_, _, let tail) = body else { Issue.record("not a status body"); return }
        #expect(tail == [Self.g3Gate.show("building"), .withheldLine, Self.g3Gate.show("done")])
        let unread = PreviewBodies.body(for: "surface:s1", snapshot: ArtifactPresentationTests.snap([(web, ArtifactPresentationTests.state("s1", .failed, log: "/tmp/x.log"))]),
                                        logTail: { _ in ["building"] }, gate: .unread)
        guard case .status(_, _, let blind) = unread else { Issue.record("not a status body"); return }
        #expect(LineGate.isWithheldWhole(blind))
    }

    @Test func backendSmokeAndOpenAPIAreGated() {
        let api = ArtifactPresentationTests.surface("b1", "api", kind: .backend, position: 0)
        let smoke = [SmokeResult(url: "http://127.0.0.1:47100/\(Self.g3Value)", method: "GET", status: 200, millis: 1, bodyPrefix: "", ok: true, error: nil),
                     SmokeResult(url: "http://127.0.0.1:47100/ok", method: "GET", status: nil, millis: 1, bodyPrefix: "", ok: false,
                                 error: "refused for \(Self.g3Value)")]
        let ops = [OpenAPIOperation(method: "GET", path: "/\(Self.g3Value)", summary: "ok"),
                   OpenAPIOperation(method: "GET", path: "/pets", summary: "uses \(Self.g3Value)")]
        let st = ArtifactPresentationTests.state("b1", .running, url: "http://127.0.0.1:47100/", log: "/tmp/api.log", smoke: smoke)
        guard case .backend(let rows, let log, let operations, _) = Self.g3Body(api, st, tail: ["listening \(Self.g3Value)"],
                                                                                 openAPI: ["b1": .operations(ops)]) else {
            Issue.record("not a backend body"); return
        }
        #expect(rows[0].path == .withheldLine && rows[0].method.text == "GET")
        #expect(rows[1].error == .withheldLine && rows[1].path.text == "/ok")
        #expect(operations[0].path == .withheldLine && operations[1].summary == .withheldLine && operations[1].path.text == "/pets")
        #expect(log == [.withheldLine])
    }

    @Test func terminalOutputIsGated() {
        let cli = ArtifactPresentationTests.surface("c1", "demo", kind: .cli, position: 0)
        let st = ArtifactPresentationTests.state("c1", .ran, message: "exit 0", outputPath: "/tmp/demo.out")
        guard case .terminal(let lines, _) = Self.g3Body(cli, st, tail: ["\u{1B}[32mok\u{1B}[0m", "abc\u{1B}[31mdef123456"]) else {
            Issue.record("not a terminal body"); return
        }
        #expect(lines.first?.text == "\u{1B}[32mok\u{1B}[0m")
        #expect(lines.count == 2 && lines[1] == .withheldLine || LineGate.isWithheldWhole(lines))
    }
}
