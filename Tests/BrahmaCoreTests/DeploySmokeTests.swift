import Foundation
import Testing
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
import BrahmaSafety

/// The deployed site's smoke check (Plan L Task 7): rounds of the hosting's smoke requests until all pass or 6 rounds ran,
/// 10 s apart (the wait is injected: these tests never sleep), no redirect followed, the expected text on `/`. Plan S Task
/// S9b: every case through the in-process helper (`InProcessHelperTransport`, the real `httpsProbe` op with a scripted curl).
@Suite(.scratch) struct DeploySmokeTests {
    /// Records each wait instead of sleeping.
    final class Sleeps: @unchecked Sendable {
        private let lock = NSLock()
        private var waits: [Duration] = []
        var all: [Duration] { lock.withLock { waits } }
        func sleep(_ d: Duration) async { lock.withLock { waits.append(d) } }
    }

    static let base = URL(string: "https://lumen.pages.dev")!

    /// Plan S Task S9b: through the in-process helper (`httpsProbe`, its curl answered by `http`), routed as the base is.
    static func run(_ http: FakeHTTPProbe, _ requests: [SmokeRequest] = [], expectText: String? = nil, sleeps: Sleeps = Sleeps(),
                    base: URL = base) async -> (ok: Bool, results: [SmokeResult]) {
        guard let via = try? SmokeHelper.test(http: http), case .allow(let transport, _) = SmokeTransport.route(base: base) else {
            Issue.record("no smoke helper or route for \(base)")
            return (false, [])
        }
        return await DeploySmoke.run(base: base, requests: requests, expectText: expectText, transport: transport, via: via,
                                     sleep: { await sleeps.sleep($0) })
    }

    @Test func retriesUntilPropagated() async {
        #expect(DeploySmoke.attempts == 6)
        #expect(DeploySmoke.interval == .seconds(10))
        let http = FakeHTTPProbe([FakeHTTPProbe.ok(404), FakeHTTPProbe.ok(404), FakeHTTPProbe.ok(200, body: "<title>Lumen</title>")])
        let sleeps = Sleeps()
        let (ok, results) = await Self.run(http, sleeps: sleeps)
        #expect(ok)
        // Three rounds, two waits of the pinned interval between them.
        #expect(http.requests.count == 3)
        #expect(sleeps.all == [DeploySmoke.interval, DeploySmoke.interval])
        // No smoke requests is `GET /` (carried-forward ruling 3).
        #expect(http.requests.allSatisfy { $0.method == "GET" && $0.url.absoluteString == "https://lumen.pages.dev/" && $0.body == nil })
        // The results are the last round's.
        #expect(results.count == 1)
        #expect(results.first?.status == 200); #expect(results.first?.ok == true); #expect(results.first?.error == nil)
        #expect(results.first?.url == "https://lumen.pages.dev/"); #expect(results.first?.method == "GET")
        #expect(results.first?.bodyPrefix == "<title>Lumen</title>")
    }

    @Test func expectTextCatchesPlaceholder() async {
        let http = FakeHTTPProbe([FakeHTTPProbe.ok(200, body: "Nothing is here yet")])
        let sleeps = Sleeps()
        let (ok, results) = await Self.run(http, expectText: "Lumen", sleeps: sleeps)
        #expect(!ok)
        #expect(http.requests.count == DeploySmoke.attempts)
        #expect(sleeps.all.count == DeploySmoke.attempts - 1)
        #expect(results.count == 1)
        #expect(results.first?.status == 200); #expect(results.first?.ok == false)
        #expect(results.first?.error == "the page does not contain the expected text")
        // The text is looked for on `/` only; with no `/` request a `GET /` is added for it, so it is never unchecked.
        let other = FakeHTTPProbe([FakeHTTPProbe.ok(200, body: "Nothing is here yet")])
        let (otherOK, otherResults) = await Self.run(other, [SmokeRequest(method: "GET", path: "/health")], expectText: "Lumen")
        #expect(!otherOK)
        #expect(otherResults.map(\.url) == ["https://lumen.pages.dev/", "https://lumen.pages.dev/health"])
        #expect(otherResults.map(\.ok) == [false, true])
        // Present: one round.
        let real = FakeHTTPProbe([FakeHTTPProbe.ok(200, body: "<html><title>Lumen</title></html>")])
        let (realOK, _) = await Self.run(real, expectText: "Lumen")
        #expect(realOK); #expect(real.requests.count == 1)
    }

    @Test func redirectIsNotFollowed() async {
        // A 301 is the answer (curl's `--max-redirs 0`: never followed): not a 2xx, so it fails every round.
        let http = FakeHTTPProbe([FakeHTTPProbe.ok(301)])
        let (ok, results) = await Self.run(http, [SmokeRequest(method: "GET", path: "/")])
        #expect(!ok)
        #expect(http.requests.count == DeploySmoke.attempts)
        #expect(http.requests.allSatisfy { $0.url.absoluteString == "https://lumen.pages.dev/" })
        #expect(results.first?.status == 301)
        #expect(results.first?.error == "expected a 2xx status, got 301")
        // `GET /old 301` expects exactly that redirect.
        let expected = FakeHTTPProbe([FakeHTTPProbe.ok(301)])
        let (redirectOK, redirectResults) = await Self.run(expected, [SmokeRequest(method: "GET", path: "/old", expectStatus: 301)])
        #expect(redirectOK)
        #expect(expected.requests.map(\.url.absoluteString) == ["https://lumen.pages.dev/old"])
        #expect(redirectResults.first?.ok == true)
        // An expected status that is not met says so.
        let wrong = FakeHTTPProbe([FakeHTTPProbe.ok(200)])
        let (wrongOK, wrongResults) = await Self.run(wrong, [SmokeRequest(method: "GET", path: "/old", expectStatus: 301)])
        #expect(!wrongOK); #expect(wrongResults.first?.error == "expected 301, got 200")
    }

    @Test func everyRequestPassesInOneRound() async throws {
        // Round 1: `/` passes, `/health` is refused; round 2: both pass. Every request is sent again each round, the body and
        // method as written.
        let http = FakeHTTPProbe([FakeHTTPProbe.ok(200), FakeHTTPProbe.refused, FakeHTTPProbe.ok(200), FakeHTTPProbe.ok(201)])
        let requests = [SmokeRequest(method: "GET", path: "/"), SmokeRequest(method: "POST", path: "/health", body: "{\"a\":1}", expectStatus: 201)]
        let (ok, results) = await Self.run(http, requests)
        #expect(ok)
        #expect(http.requests.map(\.method) == ["GET", "POST", "GET", "POST"])
        try #require(http.requests.count > 1)
        #expect(http.requests[1].body == Data("{\"a\":1}".utf8))
        #expect(results.map(\.status) == [200, 201])
        // A refused connection is the request's error.
        let down = FakeHTTPProbe([FakeHTTPProbe.refused])
        let (downOK, downResults) = await Self.run(down)
        #expect(!downOK); #expect(downResults.first?.error == "could not connect"); #expect(downResults.first?.status == nil)
    }

    @Test func pathsStayOnTheSite() async {
        // The base's own path is kept; a path never moves the request to another host.
        #expect(DeploySmoke.url(base: URL(string: "https://acme.com/app/")!, path: "/health")?.absoluteString == "https://acme.com/app/health")
        #expect(DeploySmoke.url(base: Self.base, path: "/@evil.com")?.host == "lumen.pages.dev")
        #expect(DeploySmoke.url(base: Self.base, path: "//evil.com/") == nil)
        #expect(DeploySmoke.url(base: Self.base, path: "health") == nil)
        let http = FakeHTTPProbe([FakeHTTPProbe.ok(200)])
        let (ok, results) = await Self.run(http, [SmokeRequest(method: "GET", path: "//evil.com/")])
        #expect(!ok); #expect(http.requests.isEmpty)
        #expect(results.first?.error == "the smoke path does not stay on lumen.pages.dev")
    }

    /// Cancellation (the owner's stop): no further round, request or wait, and not ok.
    @Test func cancellationEndsTheSmoke() async throws {
        let http = FakeHTTPProbe([FakeHTTPProbe.ok(404)])
        let sleeps = Sleeps()
        let task = Task { await Self.run(http, sleeps: sleeps) }
        task.cancel()
        let (ok, _) = await task.value
        #expect(!ok)
        #expect(http.requests.count <= 1 && sleeps.all.isEmpty, "\(http.requests.count) requests, \(sleeps.all.count) waits")
    }

    /// S9b fix round 2: the expected text is looked for in a `GET /` only: a `HEAD /` (no body) or a `POST /` (its own
    /// answer) is judged on its status, and a `GET /` is added for the text when the list has none.
    @Test func expectTextOnlyOnGetSlash() async {
        let http = FakeHTTPProbe([FakeHTTPProbe.ok(200, body: "<title>Lumen</title>"), FakeHTTPProbe.ok(200),
                                  FakeHTTPProbe.ok(201, body: "{\"id\":1}")])
        let (ok, results) = await Self.run(http, [SmokeRequest(method: "HEAD", path: "/"),
                                                  SmokeRequest(method: "POST", path: "/", body: "{}", expectStatus: 201)],
                                           expectText: "Lumen")
        #expect(ok, "\(results)")
        #expect(results.map(\.method) == ["GET", "HEAD", "POST"], "\(results)")
        #expect(http.requests.map(\.method) == ["GET", "HEAD", "POST"])
        // Without the text on the GET, only the GET fails.
        let missing = FakeHTTPProbe([FakeHTTPProbe.ok(200, body: "Nothing is here yet"), FakeHTTPProbe.ok(200)])
        let (missingOK, missingResults) = await Self.run(missing, [SmokeRequest(method: "HEAD", path: "/")], expectText: "Lumen")
        #expect(!missingOK)
        #expect(missingResults.map(\.ok) == [false, true] && missingResults.first?.error == "the page does not contain the expected text",
                "\(missingResults)")
    }

    /// S9b fix round 2: the whole smoke, every round and wait, runs within `DeploySmoke.budget` (awake time): a blackholed site
    /// (its helper call hanging) fails as soon as the budget is spent, mid-round, with every request saying so.
    @Test func blackholedSiteEndsAtTheBudget() async throws {
        #expect(DeploySmoke.budget == .seconds(300))
        let http = FakeHTTPProbe([FakeHTTPProbe.ok(200)])
        let via = try SmokeHelper.test(http: http, delay: .seconds(3600))
        let started = AwakeTime.now
        let (ok, results) = await DeploySmoke.run(base: Self.base, requests: [SmokeRequest(method: "GET", path: "/"), SmokeRequest(method: "GET", path: "/a")],
                                                  expectText: nil, transport: .https(host: "lumen.pages.dev"), via: via, sleep: { _ in },
                                                  budget: .milliseconds(300))
        let took = AwakeTime.now - started
        #expect(!ok)
        // Well before the hanging call would end (the margin covers a loaded test run's scheduling).
        #expect(took < .seconds(900), "\(took)")
        #expect(results.count == 2 && results.allSatisfy { !$0.ok && $0.status == nil && $0.error == DeploySmoke.overBudget(.milliseconds(300)) },
                "\(results)")
        #expect(results.map(\.url) == ["https://lumen.pages.dev/", "https://lumen.pages.dev/a"])
        #expect(http.requests.isEmpty, "the hanging call was cancelled, never answered")
        #expect(DeploySmoke.overBudget(DeploySmoke.budget) == "the smoke check ran past its 5-minute budget")
        // The wait between rounds is cut to what is left of the budget, and no round starts past it.
        let slow = FakeHTTPProbe([FakeHTTPProbe.ok(404)])
        let waits = Sleeps()
        let (slowOK, slowResults) = await DeploySmoke.run(base: Self.base, requests: [], expectText: nil, transport: .https(host: "lumen.pages.dev"),
                                                          via: try SmokeHelper.test(http: slow),
                                                          sleep: { d in await waits.sleep(d); try? await Task.sleep(for: d) },
                                                          budget: .milliseconds(400))
        #expect(!slowOK && slowResults.first?.status == 404, "\(slowResults)")
        #expect(slow.requests.count < DeploySmoke.attempts && waits.all.allSatisfy { $0 <= .milliseconds(400) }, "\(waits.all)")
    }
}
