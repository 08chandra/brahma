import Foundation

/// The `loopbackHTTP` op (Plan S Task S9, spec §6.4.4: subject `.preview`, reads only the helper binary, writes only the call
/// dir, network `.loopbackConnect(port)`): every request of one start, demo or readiness GET, in order, each with its own
/// timeout, to `127.0.0.1:<port>` (`LoopbackHTTP.send`). The args were decoded strictly (methods, targets, bodies, timeouts,
/// at most 20 requests: `LoopbackHTTPArgs`); at most 20 × 10 s, inside the op's 210 s wall.
enum LoopbackHTTPOp {
    static func run(_ args: LoopbackHTTPArgs,
                    send: (LoopbackRequest, UInt16) -> LoopbackResponse = LoopbackHTTP.send) -> HelperResult<LoopbackHTTPResult> {
        for request in args.requests {
            if let problem = request.problem { return .refused(HelperRefusal(code: HelperRefusal.badRequest, detail: problem)) }
        }
        return .ok(LoopbackHTTPResult(responses: args.requests.map { send($0, args.port) }))
    }
}
