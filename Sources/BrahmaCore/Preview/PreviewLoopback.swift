import Foundation

/// A preview's loopback requests through `brahma-helper` (Plan S Task S9, spec §6.4.4; B4, B6): readiness and demo GETs and a
/// backend's smoke requests go to the preview's own port only (`PreviewContext.port`, the engine's), in ONE helper call per
/// start, demo or readiness poll, under `.loopbackConnect(port)`, with the start's subjects (`PreviewContext.helperSubjects`,
/// resolved once by the runner). There is no in-process fallback: a helper error is the caller's to show as
/// "unavailable (helper: …)" (`HelperError.description`), never an answer.
///
/// S9 fix round 1 (Ruling S9-R1): a literal port in the surface's URL is the agent's choice, so before every call the
/// listener on the port must be the preview's own (`PortOwnership`, asked of `PreviewDependencies.listen` with the
/// preview's process group, the pid of its leader): anything else, the engine's own listeners included, and the call is
/// never made (`PreviewLoopbackError.notOwnListener`).
enum PreviewLoopback {
    /// Sends `requests` to `127.0.0.1:<c.port>` in one helper call: one response per request, in order. `group` is the
    /// preview's process group (its leader's pid); nil (no process known) refuses.
    static func send(_ c: PreviewContext, deps: PreviewDependencies, group: Int32?,
                     _ requests: [LoopbackRequest]) async throws(PreviewLoopbackError) -> [LoopbackResponse] {
        guard let subjects = c.helperSubjects else { throw .helper(.unavailable("the preview's subjects were not resolved for its requests")) }
        guard let port = UInt16(exactly: c.port), port != 0 else { throw .helper(.unavailable("the preview has no loopback port")) }
        guard let group else { throw .notOwnListener("the preview's process is not known, so its port cannot be checked") }
        switch await ownership(c, deps: deps, group: group) {
        case .own: break
        case .notListening: throw .notOwnListener("nothing of the preview's own listens on 127.0.0.1:\(port)")
        case .foreign(let why): throw .notOwnListener(why)
        }
        let args = LoopbackHTTPArgs(port: port, requests: requests)
        let network = NetworkScope.loopback(port)
        // m4: the port the helper sends to is the one port its policy lets out.
        guard network.loopbackPort == args.port else { throw .helper(.unavailable("the request's port is not the policy's")) }
        let reply: HelperReply<LoopbackHTTPResult>
        do throws(HelperError) {
            reply = try await deps.helper.run(.loopbackHTTP, args: args, principals: subjects.principals,
                                              places: HelperTargets(reach: subjects.reach), network: network)
        } catch {
            throw .helper(error)
        }
        reply.finish()
        guard reply.result.responses.count == requests.count else {
            throw .helper(.failed("the helper answered \(reply.result.responses.count) of \(requests.count) requests"))
        }
        return reply.result.responses
    }

    /// Whose listener the preview's port is (`deps.listen`, off the cooperative pool). A listener outside the group that
    /// holds the preview run's own sandbox (its process in `deps.processes`) left the group: "run it in the foreground".
    static func ownership(_ c: PreviewContext, deps: PreviewDependencies, group: Int32) async -> PortOwnership {
        let listen = deps.listen, port = c.port
        let process = deps.processes.process(group)
        return await WebAdapter.offPool { listen.ownership(port: port, group: group, sameRun: { pid in process.map { $0.sharesRun(pid) } == true }) }
    }

    /// The process group a demo may send to (S9 fix round 2, m-b): the recorded pid only while it is still exactly the
    /// server the engine spawned, proved the way a stop proves it (`PreviewRunner.orphanGroup`: the leader of its own
    /// group, ours, alive, started at the recorded `pidStart`). Nil otherwise, so the demo is refused and nothing is sent
    /// to a reused pid's group.
    static func provenGroup(_ state: PreviewState) -> Int32? {
        guard let pid = state.pid, PreviewRunner.orphanGroup(pid: pid, pidStart: state.pidStart) else { return nil }
        return pid
    }

    /// One GET of `url`'s target (its path and query) on the preview's own port.
    static func get(_ c: PreviewContext, deps: PreviewDependencies, group: Int32?, _ url: URL,
                    timeout: Duration) async throws(PreviewLoopbackError) -> LoopbackResponse {
        let responses = try await send(c, deps: deps, group: group, [LoopbackRequest(method: "GET", path: target(url), timeoutMs: millis(timeout))])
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

/// Why a preview's loopback call was not answered: the helper's error, or (Ruling S9-R1) the port's listener is not the
/// preview's own, so nothing was sent.
enum PreviewLoopbackError: Error, Equatable, CustomStringConvertible {
    case helper(HelperError)
    case notOwnListener(String)

    var description: String {
        switch self {
        case .helper(let e): e.description
        case .notOwnListener(let why): "refused: \(why)"
        }
    }
}
