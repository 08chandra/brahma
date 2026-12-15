import Testing
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

/// Plan P extra flake: the gateway's accept loop on a real loopback listener (process tier). The unit siblings are the rest of
/// `GatewayServerTests`, which serve connections over socket pairs.
@Suite(.scratch, .serialized, .processTier) struct GatewayServerProcessTests {
    /// The accept loop: a real loopback listener, a request served through it, then a clean stop (thread joined, port closed).
    @Test func acceptLoopServesAndStopsCleanly() async throws {
        let h = GatewayHarness()
        let token = h.mint().value
        let port = try h.server.start()
        #expect(port > 0)
        #expect(try h.server.start() == port, "start is idempotent")
        let fd = try #require(connectLoopback(port: port))
        let peer = TestPeer(fd: fd)
        await peer.write(rawRequest(token: token, host: "127.0.0.1:\(port)"))
        #expect(try await peer.readResponse().status == 200)
        // `stop` joins the accept thread, closes the port and cuts the open keep-alive connection.
        h.server.stop()
        #expect(!h.server.isAccepting)
        #expect(await peer.seesEOF())
        let deadline = AwakeTime.deadline(after: .seconds(testPatience))
        while h.server.activeConnections > 0, AwakeTime.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(h.server.activeConnections == 0)
        #expect(connectLoopback(port: port) == nil, "nothing listens after stop")
        h.server.stop()
    }

}
