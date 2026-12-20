import Testing
import Foundation
@testable import BrahmaEngineClient
import BrahmaModel
import BrahmaFoundation

/// The engine socket's wire (Plan R Task 14): every message survives a frame, frames are bounded and partial frames wait,
/// the owner proof is HMAC-SHA256 bound to the nonce, the type, the id and the body, and every request has its ruling-12
/// policy row.
@Suite(.scratch, .timeLimit(.minutes(1)))
struct WireTests {
    static let stamp = BuildStamp(version: "0.2.0", build: "v0.2.0-3-gabc1234")
    static let nonce = Data((0..<32).map { UInt8($0) })

    static func report() -> EngineStatusReport {
        EngineStatusReport(state: .suspended(reason: "restore"), pid: 4242, build: stamp, startedAt: Date(timeIntervalSince1970: 1_800_000_000),
                           lastTickAt: Date(timeIntervalSince1970: 1_800_000_100), runningByCompany: ["c1": 2], drainable: 3,
                           holds: [HoldLine(kind: "upgrade", detail: "update waiting", since: Date(timeIntervalSince1970: 1_800_000_050))],
                           secretsHeldNames: ["API_TOKEN"], canary: CanaryLine(passed: true, detail: "claude 2.1"),
                           doctor: DoctorLine(passed: 9, warned: 1, failed: 0), installer: .loaded)
    }

    /// One frame through and back: the same envelope, the same message.
    func roundTrip<T: Codable & Equatable>(_ message: T, type: String, kind: Envelope.Kind = .request) throws {
        let envelope = Envelope(id: 7, kind: kind, type: type, body: try Envelope.bodyOf(message))
        var buffer = try Framing.encode(envelope)
        let back = try #require(try Framing.decode(from: &buffer))
        #expect(buffer.isEmpty)
        #expect(back == envelope)
        #expect(try back.decode(T.self) == message, "\(type)")
    }

    @Test func roundTripEveryMessage() throws {
        try roundTrip(Hello(role: .app, build: Self.stamp, pid: 99), type: Hello.type)
        try roundTrip(Hello(role: .suspender, build: nil, pid: 98), type: Hello.type)
        try roundTrip(StatusRequest(), type: StatusRequest.type)
        try roundTrip(Subscribe(streams: [.state, .log]), type: Subscribe.type)
        try roundTrip(Nudge(), type: Nudge.type)
        try roundTrip(Recheck(), type: Recheck.type)
        try roundTrip(LoadSecrets(interactive: true), type: LoadSecrets.type)
        try roundTrip(Suspend(reason: "restore", holderPid: 77), type: Suspend.type)
        try roundTrip(Resume(), type: Resume.type)
        try roundTrip(Shutdown(mode: .graceful), type: Shutdown.type)
        try roundTrip(RestartForUpgrade(), type: RestartForUpgrade.type)
        try roundTrip(HoldForUpgrade(leaseSeconds: 600, holder: "h-1"), type: HoldForUpgrade.type)
        try roundTrip(ReleaseHold(holder: "h-1"), type: ReleaseHold.type)
        try roundTrip(Welcome(build: Self.stamp, schemaVersion: "v42", engineId: "e-1", state: .running, nonce: Self.nonce),
                      type: Welcome.type, kind: .response)
        try roundTrip(Welcome(build: Self.stamp, schemaVersion: "v42", engineId: "e-1", state: .running, nonce: Self.nonce,
                              capabilities: WireCapability.all), type: Welcome.type, kind: .response)
        try roundTrip(Self.report(), type: StatusRequest.type, kind: .response)
        try roundTrip(HoldStatus(held: true, leaseRemainingSeconds: 540, runningByCompany: ["c1": 1], drainable: 2), type: HoldForUpgrade.type,
                      kind: .response)
        try roundTrip(Accepted(deferredUntilResume: true), type: RestartForUpgrade.type, kind: .response)
        try roundTrip(Ack(), type: Recheck.type, kind: .response)
        for error in [WireError.ownerProofRequired, .buildMismatch(engine: Self.stamp, client: BuildStamp(version: "0.2.1", build: "x")),
                      .protocolMismatch(engine: 1, client: 2), .refused("engine suspended (pid 7)")] {
            try roundTrip(error, type: WireError.type, kind: .response)
        }
        for state: ServiceState in [.starting, .doctoring, .recovering, .running, .suspended(reason: "r"), .waitingForLock(pid: 5),
                                    .waitingForLock(pid: nil), .draining, .stopping, .stopped, .failed("why"), .crashLoop] {
            try roundTrip(ServiceEvent.state(state), type: ServiceEvent.type, kind: .event)
        }
        try roundTrip(ServiceEvent.log("tick"), type: ServiceEvent.type, kind: .event)
    }

    @Test func oversizeFrameRejected() throws {
        let big = Envelope(id: 1, kind: .event, type: ServiceEvent.type, body: .string(String(repeating: "x", count: Framing.maxFrame)))
        #expect(throws: Framing.Failure.self) { try Framing.encode(big) }
        // A length over the cap is refused from the header alone, before the body arrives.
        let n = UInt32(Framing.maxFrame + 1)
        var buffer = Data([UInt8(n >> 24), UInt8(n >> 16 & 0xff), UInt8(n >> 8 & 0xff), UInt8(n & 0xff)])
        #expect(throws: Framing.Failure.oversize(Framing.maxFrame + 1)) { try Framing.decode(from: &buffer) }
    }

    @Test func malformedJSONRejected() throws {
        for json in [Data("{not json".utf8), Data(#"{"v":1,"id":1}"#.utf8), Data(#"{"v":1,"id":-1,"kind":"request","type":"Nudge","body":{}}"#.utf8)] {
            let n = UInt32(json.count)
            var buffer = Data([0, 0, UInt8(n >> 8), UInt8(n & 0xff)]) + json
            #expect(throws: Framing.Failure.self) { try Framing.decode(from: &buffer) }
        }
    }

    /// The shape is right and the body nests: refused before it is decoded.
    @Test(arguments: [152, 500, 100_000]) func deepBodyRejected(levels: Int) throws {
        for (open, close) in [(#"{"a":"#, "}"), ("[", "]")] {
            var buffer = Self.frame(nested: levels, open, close)
            #expect(throws: Framing.Failure.malformed("tooDeep")) { try Framing.decode(from: &buffer) }
        }
        var shallow = Self.frame(nested: 63, "[", "]")
        #expect(try Framing.decode(from: &shallow)?.type == Hello.type)
    }

    static func frame(nested levels: Int, _ open: String, _ close: String) -> Data {
        let body = String(repeating: open, count: levels) + "1" + String(repeating: close, count: levels)
        let json = Data(#"{"v":\#(WireProtocol.version),"id":1,"kind":"request","type":"\#(Hello.type)","body":\#(body)}"#.utf8)
        return Data((0..<4).map { UInt8(json.count >> (24 - 8 * $0) & 0xff) }) + json
    }

    @Test func partialFrameWaits() throws {
        let first = try Framing.encode(Envelope(id: 1, kind: .request, type: Nudge.type, body: try Envelope.bodyOf(Nudge())))
        let second = try Framing.encode(Envelope(id: 2, kind: .request, type: Resume.type, body: try Envelope.bodyOf(Resume())))
        let stream = first + second
        var buffer = Data()
        var seen: [UInt64] = []
        for byte in stream {   // one byte at a time: nothing until a whole frame is in
            buffer.append(byte)
            if let envelope = try Framing.decode(from: &buffer) { seen.append(envelope.id) }
        }
        #expect(seen == [1, 2])
        #expect(buffer.isEmpty)
        var header = Data(first.prefix(3))
        #expect(try Framing.decode(from: &header) == nil)
        #expect(header.count == 3, "an incomplete frame is left in the buffer")
    }

    /// RFC 4231, test case 2.
    @Test func hmacKnownVector() {
        let mac = OwnerProof.hmac(key: Array("Jefe".utf8), message: Array("what do ya want for nothing?".utf8))
        #expect(mac.map { String(format: "%02x", $0) }.joined() == "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843")
        // A key longer than the block is hashed first (RFC 4231, test case 6).
        let long = OwnerProof.hmac(key: [UInt8](repeating: 0xaa, count: 131),
                                   message: Array("Test Using Larger Than Block-Size Key - Hash Key First".utf8))
        #expect(long.map { String(format: "%02x", $0) }.joined() == "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54")
    }

    @Test func proofBindsTypeAndId() {
        let key = Data("owner key".utf8), body = Data("{}".utf8)
        let proof = OwnerProof.make(key: key, nonce: Self.nonce, type: Recheck.type, id: 5, body: body)
        #expect(OwnerProof.verify(proof: proof, key: key, nonce: Self.nonce, type: Recheck.type, id: 5, body: body))
        #expect(!OwnerProof.verify(proof: proof, key: key, nonce: Self.nonce, type: Shutdown.type, id: 5, body: body))
        #expect(!OwnerProof.verify(proof: proof, key: key, nonce: Self.nonce, type: Recheck.type, id: 6, body: body))
        #expect(!OwnerProof.verify(proof: proof, key: Data("other key".utf8), nonce: Self.nonce, type: Recheck.type, id: 5, body: body))
        var otherNonce = Self.nonce
        otherNonce[0] ^= 1
        #expect(!OwnerProof.verify(proof: proof, key: key, nonce: otherNonce, type: Recheck.type, id: 5, body: body))
        // Length-prefixed fields: moving bytes between the type and the id is a different message.
        #expect(OwnerProof.message(nonce: Self.nonce, type: "ab", id: 1, body: body) != OwnerProof.message(nonce: Self.nonce, type: "a", id: 1, body: body))
    }

    @Test func proofBindsBodyDigest() throws {
        let key = Data("owner key".utf8)
        let a = try Envelope.canonicalBytes(try Envelope.bodyOf(Shutdown(mode: .graceful)))
        let b = try Envelope.canonicalBytes(try Envelope.bodyOf(Shutdown(mode: .now)))
        let proof = OwnerProof.make(key: key, nonce: Self.nonce, type: Shutdown.type, id: 3, body: a)
        #expect(OwnerProof.verify(proof: proof, key: key, nonce: Self.nonce, type: Shutdown.type, id: 3, body: a))
        #expect(!OwnerProof.verify(proof: proof, key: key, nonce: Self.nonce, type: Shutdown.type, id: 3, body: b))
        // The canonical bytes do not depend on key order.
        let shuffled = JSONValue.object(["b": .number(1), "a": .string("x")])
        let sorted = JSONValue.object(["a": .string("x"), "b": .number(1)])
        #expect(try Envelope.canonicalBytes(shuffled) == Envelope.canonicalBytes(sorted))
    }

    @Test func shortNonceRefused() throws {
        let key = Data("owner key".utf8), body = Data()
        let short = Data(repeating: 1, count: OwnerProof.minNonceBytes - 1)
        let proof = OwnerProof.make(key: key, nonce: short, type: Recheck.type, id: 1, body: body)
        #expect(!OwnerProof.verify(proof: proof, key: key, nonce: short, type: Recheck.type, id: 1, body: body))
        let fresh = OwnerProof.newNonce()
        #expect(fresh.count == OwnerProof.nonceBytes)
        #expect(fresh != OwnerProof.newNonce(), "a fresh nonce per connection")
    }

    /// The comparison reads every byte: no early exit inside its loop (by inspection of the source).
    @Test func verifyIsConstantTime() throws {
        let source = try String(contentsOf: Self.sources.appending(path: "BrahmaEngineClient/OwnerProof.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "static func constantTimeEqual("))
        let end = try #require(source.range(of: "\n    }\n", range: start.upperBound..<source.endIndex))
        let body = String(source[start.upperBound..<end.lowerBound])
        let loop = try #require(body.split(separator: "\n").first { $0.contains("for ") })
        #expect(loop.contains("|="), "the loop folds every byte: \(loop)")
        #expect(!loop.contains("return") && !loop.contains("break") && !loop.contains("!="), "no early exit: \(loop)")
        #expect(body.contains("return difference == 0"))
        #expect(OwnerProof.constantTimeEqual([1, 2, 3], [1, 2, 3]))
        #expect(!OwnerProof.constantTimeEqual([1, 2, 3], [1, 2, 4]))
        #expect(!OwnerProof.constantTimeEqual([1, 2, 3], [1, 2]))
        #expect(source.contains("constantTimeEqual(Array(proof)"), "verify compares through it")
    }

    @Test func everyRequestHasPolicyRow() throws {
        let keys = WireMessages.requestTypes.flatMap { RequestPolicy.keys(forType: $0.type) }
        #expect(WireMessages.requestTypes.allSatisfy { !RequestPolicy.keys(forType: $0.type).isEmpty })
        #expect(Set(keys) == Set(RequestPolicy.Key.allCases), "every row belongs to a request")
        #expect(keys.count == Set(keys).count)
        for key in RequestPolicy.Key.allCases {
            #expect(RequestPolicy.table.filter { $0.key == key }.count == 1, "\(key)")
        }
        // Every request that drives the engine needs the proof; only Hello, status, the state and changes streams and the nudge
        // do not.
        let open = Set(RequestPolicy.table.filter { $0.proof != .required }.map(\.key))
        #expect(open == [.hello, .status, .subscribeState, .subscribeChanges, .nudge])
        // `OwnerRequest` (what `send(_:ownerKey:)` is meant to sign) is exactly the types every row of which needs the proof.
        let ownerTypes = Set(WireMessages.requestTypes.filter { $0 is any OwnerRequest.Type }.map { $0.type })
        let provedTypes = Set(WireMessages.requestTypes.map { $0.type }.filter { type in
            RequestPolicy.keys(forType: type).allSatisfy { key in RequestPolicy.table.first { $0.key == key }?.proof == .required }
        })
        #expect(ownerTypes == provedTypes)
        // A Subscribe that asks for the log falls under the log row.
        let log = Envelope(id: 1, kind: .request, type: Subscribe.type, body: try Envelope.bodyOf(Subscribe(streams: [.state, .log])))
        let state = Envelope(id: 2, kind: .request, type: Subscribe.type, body: try Envelope.bodyOf(Subscribe(streams: [.state])))
        #expect(RequestPolicy.row(for: log)?.key == .subscribeLog)
        #expect(RequestPolicy.row(for: state)?.key == .subscribeState)
        #expect(RequestPolicy.row(for: Envelope(id: 3, kind: .request, type: "Nonsense", body: .null)) == nil)
    }

    @Test func proofNeverPrinted() throws {
        let envelope = Envelope(id: 4, kind: .request, type: Recheck.type, body: .object([:]), proof: "c2VjcmV0LXByb29m")
        #expect(!"\(envelope)".contains("c2VjcmV0"))
        #expect(!String(reflecting: envelope).contains("c2VjcmV0"))
        var dumped = ""
        dump(envelope, to: &dumped)
        #expect(!dumped.contains("c2VjcmV0") && dumped.contains("withheld"), "the mirror withholds it too: \(dumped)")
        #expect(Mirror(reflecting: envelope).children.allSatisfy { !"\($0.value)".contains("c2VjcmV0") })
    }

    /// SVC-4 security review: an envelope decodes only with known keys and this wire's version; a request body decodes
    /// strictly only where the service reads it (`decodeStrict`); responses stay lax (see `Envelope`).
    @Test func strictDecoding() throws {
        func frame(_ json: String) -> Data {
            let bytes = Data(json.utf8)
            let n = UInt32(bytes.count)
            return Data([UInt8(n >> 24 & 0xff), UInt8(n >> 16 & 0xff), UInt8(n >> 8 & 0xff), UInt8(n & 0xff)]) + bytes
        }
        var good = frame(#"{"v":1,"id":2,"kind":"request","type":"Nudge","body":{}}"#)
        #expect(try Framing.decode(from: &good)?.type == Nudge.type)
        for bad in [#"{"v":1,"id":2,"kind":"request","type":"Nudge","body":{},"extra":1}"#,
                    #"{"v":2,"id":2,"kind":"request","type":"Nudge","body":{}}"#] {
            var buffer = frame(bad)
            #expect(throws: Framing.Failure.self) { try Framing.decode(from: &buffer) }
        }
        let extra = Envelope(id: 3, kind: .request, type: Subscribe.type, body: .object(["streams": .array([.string("state")]), "all": .bool(true)]))
        #expect(throws: Envelope.Refused.self) { try extra.decodeStrict(Subscribe.self) }
        #expect(RequestPolicy.row(for: extra) == nil, "the service refuses a Subscribe with a key it does not know")
        #expect(try extra.decode(Subscribe.self).streams == [.state], "lax reading ignores it")
        let nested = Envelope(id: 4, kind: .request, type: Hello.type,
                              body: .object(["protocol": .number(1), "role": .string("app"), "pid": .number(9),
                                             "build": .object(["version": .string("0.2.0"), "build": .string("dev"), "x": .null])]))
        #expect(try nested.decodeStrict(Hello.self).pid == 9, "a null the encoder leaves out is not an unknown key")
        let deep = Envelope(id: 5, kind: .request, type: Hello.type,
                            body: .object(["protocol": .number(1), "role": .string("app"), "pid": .number(9),
                                           "build": .object(["version": .string("0.2.0"), "build": .string("dev"), "x": .number(1)])]))
        #expect(throws: Envelope.Refused.self) { try deep.decodeStrict(Hello.self) }
    }

    /// SVC-4 fix-check: a `Welcome` of another wire version (other keys, another body) decodes far enough to report
    /// `protocolMismatch`; any other envelope of another version is still refused.
    @Test func otherVersionWelcomeIsProtocolMismatch() throws {
        func frame(_ json: String) -> Data {
            let bytes = Data(json.utf8)
            let n = UInt32(bytes.count)
            return Data([UInt8(n >> 24 & 0xff), UInt8(n >> 16 & 0xff), UInt8(n >> 8 & 0xff), UInt8(n & 0xff)]) + bytes
        }
        var buffer = frame(#"{"v":2,"id":1,"kind":"response","type":"Hello","body":{"protocol":2,"shape":["new"]},"session":"x"}"#)
        let welcome = try #require(try Framing.decode(from: &buffer))
        #expect(welcome.v == 2 && welcome.body == .null && welcome.proof == nil)
        #expect(throws: EngineClientError.protocolMismatch(engine: 2, client: WireProtocol.version)) { try RequestCodec.welcome(welcome) }
        var other = frame(#"{"v":2,"id":2,"kind":"response","type":"StatusRequest","body":{}}"#)
        #expect(throws: Framing.Failure.self) { try Framing.decode(from: &other) }
    }

    /// SVC-4 security review: a `Welcome` whose nonce is shorter than `OwnerProof.minNonceBytes` is refused.
    @Test func shortWelcomeNonceRefused() throws {
        func welcome(_ nonce: Data) throws -> Envelope {
            Envelope(id: 1, kind: .response, type: Hello.type,
                     body: try Envelope.bodyOf(Welcome(build: Self.stamp, schemaVersion: "v1", engineId: "e", state: .running, nonce: nonce)))
        }
        #expect(throws: EngineClientError.self) { try RequestCodec.welcome(try welcome(Data(repeating: 7, count: OwnerProof.minNonceBytes - 1))) }
        #expect(try RequestCodec.welcome(try welcome(Self.nonce)).nonce == Self.nonce)
    }

    /// The service's names, from `BrahmaPaths` (the one source of truth).
    @Test func socketNamesAreBrahmaPaths() {
        let paths = BrahmaPaths(home: URL(fileURLWithPath: "/h"), workspaces: URL(fileURLWithPath: "/w"))
        #expect(paths.serviceSocket.lastPathComponent == EngineSocket.socketName)
        #expect(paths.serviceLock.lastPathComponent == EngineSocket.lockName)
        #expect(EngineSocket.runDirectory(paths) == paths.runDir)
    }

    static let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "Sources", directoryHint: .isDirectory)
}
