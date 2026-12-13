import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// One request of a `loopbackHTTP` call (Plan S Task S9, spec §6.4.4): a method of the smoke set, a request target on the
/// preview's own origin, an optional body, and its own timeout. Decoded strictly (every key present, `body` null when there
/// is none, unknown keys refused) and re-validated by the helper (`problem`), so a request that would leave the origin or
/// smuggle a header is refused before any connection.
public struct LoopbackRequest: Codable, Sendable, Equatable {
    /// The methods a request may use (the smoke set, `SmokeRequest.methods`).
    public static let methods: Set<String> = ["GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"]

    public let method: String
    /// The request target: starts with exactly one `/`, at most `HelperLimits.LoopbackHTTP.pathBytes`, printable ASCII only
    /// (no space, no control character), so it is one token of the request line.
    public let path: String
    public let body: String?
    /// At most `HelperLimits.LoopbackHTTP.requestTimeout`.
    public let timeoutMs: Int

    public init(method: String, path: String, body: String? = nil, timeoutMs: Int) {
        self.method = method; self.path = path; self.body = body; self.timeoutMs = timeoutMs
    }

    /// Why the request may not be sent, or nil.
    public var problem: String? {
        guard Self.methods.contains(method) else { return "\(HelperStrict.oneLine(method, max: 16)) is not a request method" }
        guard PathBytes.isAbsolute(path), !PathBytes.hasPrefix(path, "//") else { return "the path does not start with exactly one /" }
        guard path.utf8.count <= HelperLimits.LoopbackHTTP.pathBytes else { return "the path is over \(HelperLimits.LoopbackHTTP.pathBytes) bytes" }
        guard path.utf8.allSatisfy({ (0x21...0x7E).contains($0) }) else { return "the path holds a space, a control or a non-ASCII byte" }
        // S9b fix round 2: a HEAD carries no body (`httpsProbe`'s `--head` with `--data-binary` is curl's exit 2).
        if method == "HEAD", body != nil { return "a HEAD request carries no body" }
        if let body, body.utf8.count > HelperLimits.LoopbackHTTP.requestBodyBytes {
            return "the body is over \(HelperLimits.LoopbackHTTP.requestBodyBytes) bytes"
        }
        let maxMs = Int(HelperLimits.LoopbackHTTP.requestTimeout.components.seconds) * 1000
        guard (1...maxMs).contains(timeoutMs) else { return "the timeout is not 1 to \(maxMs) ms" }
        return nil
    }

    public init(from decoder: any Decoder) throws {
        let c = try HelperStrict.container(decoder, keys: ["method", "path", "body", "timeoutMs"], type: "loopback request")
        method = try HelperStrict.string(c, "method", max: 16)
        path = try HelperStrict.string(c, "path", max: HelperLimits.LoopbackHTTP.pathBytes)
        body = try c.decodeNil(forKey: HelperKey("body")) ? nil
            : HelperStrict.string(c, "body", max: HelperLimits.LoopbackHTTP.requestBodyBytes)
        timeoutMs = try c.decode(Int.self, forKey: HelperKey("timeoutMs"))
        if let problem { throw HelperStrict.corrupt(decoder, problem) }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: HelperKey.self)
        try c.encode(method, forKey: HelperKey("method")); try c.encode(path, forKey: HelperKey("path"))
        if let body { try c.encode(body, forKey: HelperKey("body")) } else { try c.encodeNil(forKey: HelperKey("body")) }
        try c.encode(timeoutMs, forKey: HelperKey("timeoutMs"))
    }
}

/// What one request got: its status (nil when there was no HTTP answer), its `Content-Type`, at most
/// `HelperLimits.LoopbackHTTP.bodyKept` UTF-8 bytes of its body, C0 controls but tab, CR and LF replaced (`LoopbackHTTP.kept`;
/// read: at most `bodyRead` bytes), how long it took, and what
/// went wrong (nil when it got an answer). Agent-controlled text: the engine redacts it before keeping it.
public struct LoopbackResponse: Codable, Sendable, Equatable {
    public let status: Int?
    public let contentType: String?
    public let bodyPrefix: String
    public let millis: Int
    public let error: String?

    public init(status: Int?, contentType: String?, bodyPrefix: String, millis: Int, error: String?) {
        self.status = status; self.contentType = contentType; self.bodyPrefix = bodyPrefix; self.millis = millis; self.error = error
    }

    public init(from decoder: any Decoder) throws {
        let c = try HelperStrict.container(decoder, keys: ["status", "contentType", "bodyPrefix", "millis", "error"], type: "loopback response")
        status = try c.decodeNil(forKey: HelperKey("status")) ? nil : c.decode(Int.self, forKey: HelperKey("status"))
        contentType = try c.decodeNil(forKey: HelperKey("contentType")) ? nil
            : HelperStrict.string(c, "contentType", max: HelperLimits.LoopbackHTTP.headerValueBytes)
        // S9 fix round 1 (Ruling S9-R2): at most `bodyKept` UTF-8 bytes, no C0 control but tab, CR and LF (`LoopbackHTTP.kept`).
        bodyPrefix = try HelperStrict.string(c, "bodyPrefix", max: HelperLimits.LoopbackHTTP.bodyKept)
        guard !LoopbackHTTP.holdsControl(bodyPrefix) else { throw HelperStrict.corrupt(decoder, "the body kept holds a control character") }
        millis = try c.decode(Int.self, forKey: HelperKey("millis"))
        error = try c.decodeNil(forKey: HelperKey("error")) ? nil : HelperStrict.string(c, "error", max: HelperLimits.detailBytes)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: HelperKey.self)
        if let status { try c.encode(status, forKey: HelperKey("status")) } else { try c.encodeNil(forKey: HelperKey("status")) }
        if let contentType { try c.encode(contentType, forKey: HelperKey("contentType")) } else { try c.encodeNil(forKey: HelperKey("contentType")) }
        try c.encode(bodyPrefix, forKey: HelperKey("bodyPrefix")); try c.encode(millis, forKey: HelperKey("millis"))
        if let error { try c.encode(error, forKey: HelperKey("error")) } else { try c.encodeNil(forKey: HelperKey("error")) }
    }
}

/// `loopbackHTTP`'s args: the preview's one port and its requests (at most `HelperLimits.LoopbackHTTP.maxRequests`), all of
/// one start, demo or readiness GET in one call.
public struct LoopbackHTTPArgs: Codable, Sendable, Equatable {
    public let port: UInt16
    public let requests: [LoopbackRequest]

    public init(port: UInt16, requests: [LoopbackRequest]) { self.port = port; self.requests = requests }

    public init(from decoder: any Decoder) throws {
        let c = try HelperStrict.container(decoder, keys: ["port", "requests"], type: "loopbackHTTP request")
        port = try c.decode(UInt16.self, forKey: HelperKey("port"))
        requests = try c.decode([LoopbackRequest].self, forKey: HelperKey("requests"))
        guard port != 0 else { throw HelperStrict.corrupt(decoder, "port 0") }
        guard (1...HelperLimits.LoopbackHTTP.maxRequests).contains(requests.count) else {
            throw HelperStrict.corrupt(decoder, "a call sends 1 to \(HelperLimits.LoopbackHTTP.maxRequests) requests")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: HelperKey.self)
        try c.encode(port, forKey: HelperKey("port")); try c.encode(requests, forKey: HelperKey("requests"))
    }
}

/// `loopbackHTTP`'s result: one response per request, in order.
public struct LoopbackHTTPResult: Codable, Sendable, Equatable {
    public let responses: [LoopbackResponse]

    public init(responses: [LoopbackResponse]) { self.responses = responses }

    public init(from decoder: any Decoder) throws {
        let c = try HelperStrict.container(decoder, keys: ["responses"], type: "loopbackHTTP result")
        responses = try c.decode([LoopbackResponse].self, forKey: HelperKey("responses"))
        guard responses.count <= HelperLimits.LoopbackHTTP.maxRequests else { throw HelperStrict.corrupt(decoder, "more responses than requests") }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: HelperKey.self)
        try c.encode(responses, forKey: HelperKey("responses"))
    }
}

/// A minimal HTTP/1.1 client over a BSD socket to `127.0.0.1:<port>` only (spec §6.4.4, architect's call: no CFNetwork mach
/// services inside Seatbelt). It takes a port, never a host, so it cannot be pointed anywhere else; inside the helper the
/// profile's `.loopbackConnect(port)` lets out that one port and nothing more. It sends `Connection: close`,
/// `Host: 127.0.0.1:<port>`, `Content-Length` (and `Content-Type: application/json` with a body, as the engine's probe did);
/// it follows no redirect (a 3xx is the answer), and has no TLS, cookies or proxy. Headers over
/// `HelperLimits.LoopbackHTTP.headerBytes` are refused; an interim 1xx head is skipped; at most `bodyRead` bytes of a body
/// are read (chunked or `Content-Length` or to the close), and at most `bodyKept` bytes kept (`kept`).
public enum LoopbackHTTP {
    /// Sends `request` to `127.0.0.1:port`. Never throws: what went wrong is the response's `error`.
    public static func send(_ request: LoopbackRequest, port: UInt16) -> LoopbackResponse {
        let started = AwakeTime.now
        func elapsedMillis() -> Int {
            let d = started.duration(to: AwakeTime.now)
            return Int(d.components.seconds) * 1000 + Int(d.components.attoseconds / 1_000_000_000_000_000)
        }
        func failure(_ why: String, status: Int? = nil) -> LoopbackResponse {
            LoopbackResponse(status: status, contentType: nil, bodyPrefix: "", millis: elapsedMillis(), error: why)
        }
        if let problem = request.problem { return failure(problem) }
        guard port != 0 else { return failure("port 0") }
        let deadline = started.advanced(by: .milliseconds(request.timeoutMs))
        let connection: Connection
        switch Connection.make(port: port, deadline: deadline) {
        case .success(let c): connection = c
        case .failure(let why): return failure(why.text)
        }
        defer { connection.close() }
        let body = Data((request.body ?? "").utf8)
        var head = "\(request.method) \(request.path) HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nConnection: close\r\n"
        if request.body != nil { head += "Content-Type: application/json\r\n" }
        if request.body != nil || ["POST", "PUT", "PATCH"].contains(request.method) { head += "Content-Length: \(body.count)\r\n" }
        head += "Accept: */*\r\nUser-Agent: brahma-helper\r\n\r\n"
        if let why = connection.write(Data(head.utf8) + body, deadline: deadline) { return failure(why.text) }

        // The head: read until the blank line, at most `headerBytes`. S9 fix round 1 (m2): an interim head (1xx other than
        // 101, such as `100 Continue`) is skipped and the next one read, at most `interimHeads` of them.
        var buffer = [UInt8]()
        var answered = false
        var interim = 0
        var parsed: Head
        while true {
            var headEnd = Self.find([13, 10, 13, 10], in: buffer)
            while headEnd == nil {
                if buffer.count > HelperLimits.LoopbackHTTP.headerBytes {
                    return failure("the response headers are over \(HelperLimits.LoopbackHTTP.headerBytes) bytes")
                }
                switch connection.read(deadline: deadline) {
                case .failure(let why): return failure(why.text)
                case .success(let chunk):
                    if chunk.isEmpty {
                        return failure(buffer.isEmpty && !answered ? "the server closed the connection without an answer" : "not an HTTP response")
                    }
                    buffer += chunk
                    headEnd = Self.find([13, 10, 13, 10], in: buffer)
                }
            }
            guard let end = headEnd, end <= HelperLimits.LoopbackHTTP.headerBytes else {
                return failure("the response headers are over \(HelperLimits.LoopbackHTTP.headerBytes) bytes")
            }
            guard let head = Head.parse(Array(buffer[..<end])) else { return failure("not an HTTP response") }
            buffer = Array(buffer[(end + 4)...])
            answered = true
            if (100...199).contains(head.status), head.status != 101 {
                interim += 1
                guard interim <= Self.interimHeads else { return failure("more than \(Self.interimHeads) interim responses") }
                continue
            }
            parsed = head
            break
        }
        var rest = buffer
        let cap = HelperLimits.LoopbackHTTP.bodyRead
        var bodyBytes: [UInt8] = []
        let noBody = request.method == "HEAD" || (100...199).contains(parsed.status) || parsed.status == 204 || parsed.status == 304
        if !noBody {
            if parsed.chunked {
                // Raw bytes are read until the decoded body reaches the cap, the last chunk arrives, or the framing is bad;
                // the raw read is bounded too (chunk-size lines and extensions included).
                let rawCap = cap * 2 + HelperLimits.LoopbackHTTP.headerBytes
                while true {
                    let decoded = Self.dechunk(rest, cap: cap)
                    bodyBytes = decoded.body
                    if decoded.done || bodyBytes.count >= cap || rest.count >= rawCap { break }
                    guard case .success(let chunk) = connection.read(deadline: deadline), !chunk.isEmpty else { break }
                    rest += chunk
                }
            } else {
                let wanted = min(parsed.contentLength ?? Int.max, cap)
                bodyBytes = Array(rest.prefix(wanted))
                while bodyBytes.count < wanted {
                    guard case .success(let chunk) = connection.read(deadline: deadline), !chunk.isEmpty else { break }
                    bodyBytes += chunk.prefix(wanted - bodyBytes.count)
                }
                rest = []
            }
        }
        return LoopbackResponse(status: parsed.status, contentType: parsed.contentType, bodyPrefix: kept(bodyBytes.prefix(cap)),
                                millis: elapsedMillis(), error: nil)
    }

    /// The most interim (1xx) heads skipped before the final one.
    static let interimHeads = 8

    /// The body a response keeps (S9 fix round 1, Ruling S9-R2): `bytes` decoded as UTF-8 (an invalid sequence becomes
    /// U+FFFD), every C0 control other than tab, CR and LF replaced by U+FFFD, then cut to at most
    /// `HelperLimits.LoopbackHTTP.bodyKept` UTF-8 bytes on a Unicode scalar boundary. In the response's JSON each kept byte is at
    /// most two (an escaped quote, backslash, tab, CR or LF), so 20 maximal responses stay well inside
    /// `HelperLimits.responseBytes`.
    public static func kept(_ bytes: some Sequence<UInt8>) -> String {
        let decoded = String(decoding: Array(bytes), as: UTF8.self)
        var clean = String.UnicodeScalarView()
        for scalar in decoded.unicodeScalars {
            clean.append(scalar.value < 0x20 && scalar != "\t" && scalar != "\r" && scalar != "\n" ? "\u{FFFD}" : scalar)
        }
        // S9 fix round 2: cut by Unicode scalar, not by grapheme cluster, so one huge leading cluster (a base letter with
        // thousands of combining marks) still keeps its first `bodyKept` bytes instead of nothing.
        var out = String.UnicodeScalarView()
        var used = 0
        for scalar in clean {
            let n = UTF8.width(scalar)
            if used + n > HelperLimits.LoopbackHTTP.bodyKept { break }
            out.append(scalar)
            used += n
        }
        return String(out)
    }

    /// Whether `text` holds a C0 control other than tab, CR and LF (never in a body `kept` returns).
    static func holdsControl(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.value < 0x20 && $0 != "\t" && $0 != "\r" && $0 != "\n" }
    }

    /// The index of `needle` in `haystack`, or nil.
    static func find(_ needle: [UInt8], in haystack: [UInt8]) -> Int? {
        guard haystack.count >= needle.count else { return nil }
        for i in 0...(haystack.count - needle.count) where haystack[i] == needle[0] {
            if Array(haystack[i..<(i + needle.count)]) == needle { return i }
        }
        return nil
    }

    /// The body of a chunked transfer so far, at most `cap` bytes; `done` once the last chunk was seen or the framing is not
    /// chunked framing (what was decoded so far is kept).
    static func dechunk(_ raw: [UInt8], cap: Int) -> (body: [UInt8], done: Bool) {
        var body: [UInt8] = []
        var i = 0
        while true {
            guard let lineEnd = find([13, 10], in: Array(raw[i...])) else { return (body, false) }
            let line = String(decoding: raw[i..<(i + lineEnd)], as: UTF8.self)
            let sizeText = line.split(separator: ";", maxSplits: 1).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            guard !sizeText.isEmpty, sizeText.count <= 8, let size = Int(sizeText, radix: 16), size >= 0 else { return (body, true) }
            if size == 0 { return (body, true) }
            let start = i + lineEnd + 2
            let available = max(0, min(size, raw.count - start))
            body += raw[start..<(start + available)]
            if body.count >= cap { return (Array(body.prefix(cap)), true) }
            guard raw.count >= start + size + 2 else { return (body, false) }
            i = start + size + 2
        }
    }

    /// A parsed response head.
    struct Head {
        let status: Int
        let contentType: String?
        let contentLength: Int?
        let chunked: Bool

        static func parse(_ bytes: [UInt8]) -> Head? {
            let text = String(decoding: bytes, as: UTF8.self)
            let lines = text.components(separatedBy: "\r\n")
            guard let statusLine = lines.first else { return nil }
            let parts = statusLine.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count >= 2, PathBytes.hasPrefix(parts[0], "HTTP/1."), parts[1].count == 3, let status = Int(parts[1]),
                  (100...599).contains(status) else { return nil }
            var contentType: String?, contentLength: Int?, chunked = false
            for line in lines.dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { continue }
                let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                switch name {
                case "content-type":
                    // At most 256 characters, so at most `headerValueBytes` bytes.
                    contentType = HelperStrict.oneLine(value, max: HelperLimits.LoopbackHTTP.headerValueBytes / 4)
                case "content-length": contentLength = Int(value).flatMap { $0 >= 0 ? $0 : nil }
                case "transfer-encoding": chunked = value.lowercased().contains("chunked")
                default: break
                }
            }
            return Head(status: status, contentType: contentType, contentLength: contentLength, chunked: chunked)
        }
    }

    /// Why a socket step failed, as the response's error.
    struct Failure: Error {
        let text: String
        static func errno(_ what: String, _ err: Int32) -> Failure {
            if err == ECONNREFUSED { return Failure(text: "connection refused") }
            return Failure(text: "\(what): \(String(cString: strerror(err)))")
        }
        static let timedOut = Failure(text: "timed out")
    }

    /// One non-blocking TCP connection to `127.0.0.1:<port>`, every step bounded by the request's deadline.
    struct Connection {
        let fd: Int32

        static func make(port: UInt16, deadline: SuspendingClock.Instant) -> Result<Connection, Failure> {
            #if canImport(Darwin)
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            #else
            let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
            #endif
            guard fd >= 0 else { return .failure(.errno("socket", errno)) }
            let flags = fcntl(fd, F_GETFL)
            guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
                let err = errno
                closeSocket(fd)
                return .failure(.errno("socket", err))
            }
            #if canImport(Darwin)
            var one: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            #endif
            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = port.bigEndian
            addr.sin_addr.s_addr = inet_addr("127.0.0.1")
            let r = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            if r != 0 {
                guard errno == EINPROGRESS else {
                    let err = errno
                    closeSocket(fd)
                    return .failure(.errno("connect", err))
                }
                guard wait(fd, events: Int16(POLLOUT), deadline: deadline) else {
                    closeSocket(fd)
                    return .failure(.timedOut)
                }
                var err: Int32 = 0
                var len = socklen_t(MemoryLayout<Int32>.size)
                guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len) == 0, err == 0 else {
                    closeSocket(fd)
                    return .failure(.errno("connect", err == 0 ? errno : err))
                }
            }
            return .success(Connection(fd: fd))
        }

        /// Writes all of `data`, or says why not.
        func write(_ data: Data, deadline: SuspendingClock.Instant) -> Failure? {
            var offset = 0
            while offset < data.count {
                let n = data.withUnsafeBytes { raw -> Int in
                    #if canImport(Darwin)
                    return Darwin.send(fd, raw.baseAddress! + offset, data.count - offset, 0)
                    #else
                    return Glibc.send(fd, raw.baseAddress! + offset, data.count - offset, Int32(MSG_NOSIGNAL))
                    #endif
                }
                if n > 0 { offset += n; continue }
                if n < 0, errno == EINTR { continue }
                if n < 0, errno == EAGAIN || errno == EWOULDBLOCK {
                    guard Self.wait(fd, events: Int16(POLLOUT), deadline: deadline) else { return .timedOut }
                    continue
                }
                return .errno("send", errno)
            }
            return nil
        }

        /// The next bytes (empty at the end of the stream), or why none came before `deadline`.
        func read(deadline: SuspendingClock.Instant) -> Result<[UInt8], Failure> {
            var buffer = [UInt8](repeating: 0, count: 16 * 1024)
            while true {
                let n = buffer.withUnsafeMutableBytes { recv(fd, $0.baseAddress, $0.count, 0) }
                if n > 0 { return .success(Array(buffer[0..<n])) }
                if n == 0 { return .success([]) }
                if errno == EINTR { continue }
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    guard Self.wait(fd, events: Int16(POLLIN), deadline: deadline) else { return .failure(.timedOut) }
                    continue
                }
                return .failure(.errno("recv", errno))
            }
        }

        func close() { closeSocket(fd) }

        /// Polls `fd` for `events` until `deadline`: true when ready (or in error, which the next call reports).
        static func wait(_ fd: Int32, events: Int16, deadline: SuspendingClock.Instant) -> Bool {
            while true {
                let left = AwakeTime.now.duration(to: deadline)
                guard left > .zero else { return false }
                let ms = Int32(min(Int64(left.components.seconds) * 1000 + Int64(left.components.attoseconds / 1_000_000_000_000_000) + 1, 1000))
                var pfd = pollfd(fd: fd, events: events, revents: 0)
                let r = poll(&pfd, 1, ms)
                if r > 0 { return true }
                if r < 0, errno != EINTR { return true }
            }
        }
    }
}

/// `close(2)`, named apart from `Connection.close()`.
private func closeSocket(_ fd: Int32) {
    #if canImport(Darwin)
    _ = Darwin.close(fd)
    #else
    _ = Glibc.close(fd)
    #endif
}
