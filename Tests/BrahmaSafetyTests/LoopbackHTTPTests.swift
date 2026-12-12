import Testing
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import BrahmaSafety

/// Plan S Task S9 (spec §6.4.4): `LoopbackHTTP`, the helper's HTTP/1.1 client over a BSD socket to `127.0.0.1:<port>` only,
/// against an in-test socket server: the status and a capped body prefix; a redirect is the answer; chunked and
/// `Content-Length` bodies capped; oversized headers refused; a slow server timed out; and a request whose target would
/// leave the origin (or smuggle a header) refused before any connection. The API takes only a port, never a host.
@Suite(.scratch) struct LoopbackHTTPTests {
    /// A one-shot loopback server: accepts connections on a kernel-assigned port, records what each sent (up to the blank line
    /// and its `Content-Length` body), and answers each with `reply` (nil: never answers, holds the connection).
    final class TinyServer: @unchecked Sendable {
        let fd: Int32
        let port: UInt16
        private let lock = NSLock()
        private var received: [String] = []
        private var accepted = 0
        private let reply: (@Sendable (String) -> Data)?
        private var open: [Int32] = []

        init(reply: (@Sendable (String) -> Data)?) throws {
            self.reply = reply
            #if canImport(Darwin)
            let s = socket(AF_INET, SOCK_STREAM, 0)
            #else
            let s = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
            #endif
            var one: Int32 = 1
            _ = setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_addr.s_addr = inet_addr("127.0.0.1")
            addr.sin_port = 0
            let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            guard s >= 0, bound == 0, listen(s, 16) == 0 else { throw CocoaError(.fileNoSuchFile) }
            var out = sockaddr_in(), len = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafeMutablePointer(to: &out) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s, $0, &len) } }
            fd = s
            port = UInt16(bigEndian: out.sin_port)
            let thread = Thread { [self] in self.serve() }
            thread.start()
        }

        var requests: [String] { lock.withLock { received } }
        var connections: Int { lock.withLock { accepted } }

        private func serve() {
            while true {
                let c = accept(fd, nil, nil)
                if c < 0 { return }
                lock.withLock { accepted += 1; open.append(c) }
                var data = Data()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while true {
                    let n = recv(c, &buffer, buffer.count, 0)
                    if n <= 0 { break }
                    data.append(contentsOf: buffer[0..<n])
                    let text = String(decoding: data, as: UTF8.self)
                    if let headEnd = text.range(of: "\r\n\r\n") {
                        let head = text[..<headEnd.lowerBound].lowercased()
                        let length = head.components(separatedBy: "\r\n").first { $0.hasPrefix("content-length:") }
                            .flatMap { Int($0.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) } ?? 0
                        if data.count >= text.distance(from: text.startIndex, to: headEnd.upperBound) + length { break }
                    }
                }
                let request = String(decoding: data, as: UTF8.self)
                lock.withLock { received.append(request) }
                guard let reply else { continue }    // never answers; the connection stays open until `stop`
                let answer = reply(request)
                _ = answer.withUnsafeBytes { raw in send(c, raw.baseAddress, raw.count, 0) }
                lock.withLock { open.removeAll { $0 == c } }
                _ = closeFd(c)
            }
        }

        func stop() {
            shutdown(fd, Int32(SHUT_RDWR))
            _ = closeFd(fd)
            for c in lock.withLock({ open }) { _ = closeFd(c) }
        }
    }

    static func closeFd(_ fd: Int32) -> Int32 {
        #if canImport(Darwin)
        Darwin.close(fd)
        #else
        Glibc.close(fd)
        #endif
    }

    static func get(_ path: String, timeoutMs: Int = 2000) -> LoopbackRequest {
        LoopbackRequest(method: "GET", path: path, timeoutMs: timeoutMs)
    }

    @Test func statusAndBodyPrefix() throws {
        let server = try TinyServer { _ in Data("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 5\r\n\r\nhello".utf8) }
        defer { server.stop() }
        let r = LoopbackHTTP.send(Self.get("/health?x=1"), port: server.port)
        #expect(r.status == 200 && r.contentType == "text/plain" && r.bodyPrefix == "hello" && r.error == nil, "\(r)")
        let posted = LoopbackHTTP.send(LoopbackRequest(method: "POST", path: "/items", body: "{\"a\":1}", timeoutMs: 2000), port: server.port)
        #expect(posted.status == 200, "\(posted)")
        let sent = server.requests
        try #require(sent.count == 2)
        #expect(sent[0].hasPrefix("GET /health?x=1 HTTP/1.1\r\n"))
        #expect(sent[0].contains("\r\nHost: 127.0.0.1:\(server.port)\r\n") && sent[0].contains("\r\nConnection: close\r\n"))
        #expect(sent[1].hasPrefix("POST /items HTTP/1.1\r\n") && sent[1].contains("\r\nContent-Length: 7\r\n") && sent[1].hasSuffix("\r\n\r\n{\"a\":1}"))
    }

    @Test func redirectIsAnswerNotFollowed() throws {
        let server = try TinyServer { _ in Data("HTTP/1.1 301 Moved Permanently\r\nLocation: http://127.0.0.1:1/elsewhere\r\nContent-Length: 0\r\n\r\n".utf8) }
        defer { server.stop() }
        let r = LoopbackHTTP.send(Self.get("/"), port: server.port)
        #expect(r.status == 301 && r.error == nil, "\(r)")
        #expect(server.connections == 1)
    }

    @Test func chunkedAndContentLengthBodiesCapped() throws {
        let kept = HelperLimits.LoopbackHTTP.bodyKept
        let small = try TinyServer { _ in Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nhel\r\n2;ext=1\r\nlo\r\n0\r\n\r\n".utf8) }
        defer { small.stop() }
        #expect(LoopbackHTTP.send(Self.get("/"), port: small.port).bodyPrefix == "hello")
        let chunk = String(repeating: "a", count: 3000)
        let chunked = String(repeating: "BB8\r\n" + chunk + "\r\n", count: 30) + "0\r\n\r\n"    // 0xBB8 = 3000, 90 000 bytes in all
        let big = try TinyServer { _ in Data(("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n" + chunked).utf8) }
        defer { big.stop() }
        let c = LoopbackHTTP.send(Self.get("/"), port: big.port)
        #expect(c.status == 200 && c.bodyPrefix == String(repeating: "a", count: kept), "\(c.bodyPrefix.count)")
        let body = String(repeating: "b", count: 100_000)
        let long = try TinyServer { _ in Data("HTTP/1.1 200 OK\r\nContent-Length: 100000\r\n\r\n\(body)".utf8) }
        defer { long.stop() }
        let l = LoopbackHTTP.send(Self.get("/"), port: long.port)
        #expect(l.status == 200 && l.bodyPrefix == String(repeating: "b", count: kept), "\(l.bodyPrefix.count)")
        // No length, no chunking: read to the close, capped the same.
        let toClose = try TinyServer { _ in Data("HTTP/1.1 200 OK\r\n\r\n\(body)".utf8) }
        defer { toClose.stop() }
        #expect(LoopbackHTTP.send(Self.get("/"), port: toClose.port).bodyPrefix.count == kept)
        // A HEAD answer has no body, whatever its length says.
        let head = try TinyServer { _ in Data("HTTP/1.1 200 OK\r\nContent-Length: 50\r\n\r\n".utf8) }
        defer { head.stop() }
        let h = LoopbackHTTP.send(LoopbackRequest(method: "HEAD", path: "/", timeoutMs: 2000), port: head.port)
        #expect(h.status == 200 && h.bodyPrefix.isEmpty && h.error == nil, "\(h)")
    }

    @Test func oversizedHeadersRefused() throws {
        let filler = String(repeating: "x", count: HelperLimits.LoopbackHTTP.headerBytes + 100)
        let server = try TinyServer { _ in Data("HTTP/1.1 200 OK\r\nX-Filler: \(filler)\r\nContent-Length: 2\r\n\r\nok".utf8) }
        defer { server.stop() }
        let r = LoopbackHTTP.send(Self.get("/"), port: server.port)
        #expect(r.status == nil && r.error?.contains("headers are over") == true, "\(r)")
        // Not HTTP at all.
        let garbage = try TinyServer { _ in Data("SSH-2.0-OpenSSH\r\n\r\n".utf8) }
        defer { garbage.stop() }
        #expect(LoopbackHTTP.send(Self.get("/"), port: garbage.port).error == "not an HTTP response")
    }

    @Test func slowServerTimesOut() throws {
        let server = try TinyServer(reply: nil)
        defer { server.stop() }
        let started = Date()
        let r = LoopbackHTTP.send(Self.get("/", timeoutMs: 300), port: server.port)
        #expect(r.status == nil && r.error == "timed out", "\(r)")
        #expect(Date().timeIntervalSince(started) < 3)
        // Nobody listening: refused at once.
        let closed = try TinyServer(reply: nil)
        let port = closed.port
        closed.stop()
        #expect(LoopbackHTTP.send(Self.get("/"), port: port).error == "connection refused")
    }

    /// The API takes a port, never a host (there is no way to name another one); a target that would leave the origin
    /// (`//evil` is a network-path reference), carry a space or a line break (a smuggled header), or a method outside the set
    /// is refused before any connection; and the helper's strict decoding refuses the same in a request.
    @Test func nonLoopbackHostRejectedBeforeConnect() throws {
        let server = try TinyServer { _ in Data("HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n".utf8) }
        defer { server.stop() }
        for bad in [Self.get("//evil.example/x"), Self.get("http://evil.example/"), Self.get("/a b"), Self.get("/x\r\nHost: evil"),
                    Self.get("/ü"), LoopbackRequest(method: "CONNECT", path: "/", timeoutMs: 2000), Self.get("/", timeoutMs: 0),
                    Self.get("/", timeoutMs: 10_001), Self.get("/" + String(repeating: "a", count: 2048))] {
            let r = LoopbackHTTP.send(bad, port: server.port)
            #expect(r.status == nil && r.error != nil, "\(bad)")
        }
        #expect(server.connections == 0)
        let dir = try tempDir().resolvedForSandbox
        func call(_ args: String) throws -> HelperRefusal? {
            let input = Data(#"{"v":1,"op":"loopbackHTTP","callDir":"\#(dir.path)","git":null,"args":\#(args)}"#.utf8)
            let decoded = try HelperResponse<HelperOpaque>.decode(HelperServer.handle(input, op: "loopbackHTTP"))
            if case .refused(let r) = decoded.result { return r }
            return nil
        }
        let ok = #"{"method":"GET","path":"/","body":null,"timeoutMs":1000}"#
        for args in [#"{"port":\#(server.port),"requests":[{"method":"GET","path":"//evil","body":null,"timeoutMs":1000}]}"#,
                     #"{"port":\#(server.port),"requests":[{"method":"GET","path":"/","timeoutMs":1000}]}"#,
                     #"{"port":\#(server.port),"requests":[{"method":"GET","path":"/","body":null,"timeoutMs":1000,"host":"evil"}]}"#,
                     #"{"port":0,"requests":[\#(ok)]}"#, #"{"port":\#(server.port),"requests":[]}"#,
                     #"{"port":\#(server.port),"host":"10.0.0.1","requests":[\#(ok)]}"#,
                     #"{"port":\#(server.port),"requests":[\#(Array(repeating: ok, count: 21).joined(separator: ","))]}"#] {
            #expect(try call(args)?.code == HelperRefusal.badRequest, "\(args)")
        }
        #expect(server.connections == 0)
        // The op itself: one response per request, in order.
        let two = #"{"port":\#(server.port),"requests":[\#(ok),\#(ok)]}"#
        let input = Data(#"{"v":1,"op":"loopbackHTTP","callDir":"\#(dir.path)","git":null,"args":\#(two)}"#.utf8)
        let decoded = try HelperResponse<LoopbackHTTPResult>.decode(HelperServer.handle(input, op: "loopbackHTTP"))
        guard case .ok(let result) = decoded.result else { Issue.record("refused: \(decoded.result)"); return }
        #expect(result.responses.map(\.status) == [200, 200])
    }
}
