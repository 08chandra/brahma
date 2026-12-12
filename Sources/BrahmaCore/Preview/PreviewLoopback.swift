import Foundation

/// A preview's loopback requests through `brahma-helper` (Plan S Task S9, spec §6.4.4; B4, B6): readiness and demo GETs and a
/// backend's smoke requests go to the preview's own port only (`PreviewContext.port`, the engine's), in ONE helper call per
/// start, demo or readiness poll, under `.loopbackConnect(port)`, with the start's subjects (`PreviewContext.helperSubjects`,
/// resolved once by the runner). There is no in-process fallback: a helper error is the caller's to show as
/// "unavailable (helper: …)" (`HelperError.description`), never an answer.
enum PreviewLoopback {
    /// Sends `requests` to `127.0.0.1:<c.port>` in one helper call: one response per request, in order.
    static func send(_ c: PreviewContext, helper: HelperClient, _ requests: [LoopbackRequest]) async throws(HelperError) -> [LoopbackResponse] {
        guard let subjects = c.helperSubjects else { throw .unavailable("the preview's subjects were not resolved for its requests") }
        guard let port = UInt16(exactly: c.port), port != 0 else { throw .unavailable("the preview has no loopback port") }
        let reply: HelperReply<LoopbackHTTPResult> = try await helper.run(.loopbackHTTP, args: LoopbackHTTPArgs(port: port, requests: requests),
                                                                           principals: subjects.principals,
                                                                           places: HelperTargets(reach: subjects.reach), network: .loopback(port))
        reply.finish()
        guard reply.result.responses.count == requests.count else {
            throw .failed("the helper answered \(reply.result.responses.count) of \(requests.count) requests")
        }
        return reply.result.responses
    }

    /// One GET of `url`'s target (its path and query) on the preview's own port.
    static func get(_ c: PreviewContext, helper: HelperClient, _ url: URL, timeout: Duration) async throws(HelperError) -> LoopbackResponse {
        let responses = try await send(c, helper: helper, [LoopbackRequest(method: "GET", path: target(url), timeoutMs: millis(timeout))])
        return responses[0]
    }

    /// The request target of `url`: its percent-encoded path (`/` when empty) and query; no fragment.
    static func target(_ url: URL) -> String {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return "/" }
        let path = parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath
        return path + (parts.percentEncodedQuery.map { "?" + $0 } ?? "")
    }

    static func millis(_ d: Duration) -> Int {
        max(1, Int(d.components.seconds) * 1000 + Int(d.components.attoseconds / 1_000_000_000_000_000))
    }
}
