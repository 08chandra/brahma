import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// `httpsProbe`'s args (Plan S Task S9b, spec §6.4.4 "How `httpsProbe` works"): the engine's curl (`ToolPaths.curl`, which
/// must be `/usr/bin/curl`: the policy's one child program), the port of the egress proxy whose allow-list is exactly `host`,
/// the deployed site's host (a name, never an IP literal) and one round's requests (S9's `LoopbackRequest`; each `path` the
/// target of an engine-built `DeploySmoke.url(base:path:)`). Decoded strictly; every request re-validated.
public struct HTTPSProbeArgs: Codable, Sendable, Equatable {
    public let curl: String
    public let proxyPort: UInt16
    public let host: String
    public let requests: [LoopbackRequest]

    public init(curl: String, proxyPort: UInt16, host: String, requests: [LoopbackRequest]) {
        self.curl = curl; self.proxyPort = proxyPort; self.host = host; self.requests = requests
    }

    /// Why the args may not run, or nil: another curl, port 0, a host that is no host name (an IP literal, a wildcard, a
    /// port or a path in it), or 0 or more than 20 requests.
    public var problem: String? {
        guard curl == ToolPaths.preferredCurl else { return "\(HelperStrict.oneLine(curl, max: 80)) is not the engine's curl" }
        guard proxyPort != 0 else { return "the egress proxy's port is 0" }
        guard HTTPSProbeOp.isSiteHost(host) else { return "\(HelperStrict.oneLine(host, max: 80)) is not a site's host name" }
        guard (1...HelperLimits.LoopbackHTTP.maxRequests).contains(requests.count) else {
            return "a round sends 1 to \(HelperLimits.LoopbackHTTP.maxRequests) requests"
        }
        return nil
    }

    public init(from decoder: any Decoder) throws {
        let c = try HelperStrict.container(decoder, keys: ["curl", "proxyPort", "host", "requests"], type: "httpsProbe request")
        curl = try HelperStrict.string(c, "curl", max: HelperLimits.pathBytes)
        proxyPort = try c.decode(UInt16.self, forKey: HelperKey("proxyPort"))
        host = try HelperStrict.string(c, "host", max: 253)
        requests = try c.decode([LoopbackRequest].self, forKey: HelperKey("requests"))
        if let problem { throw HelperStrict.corrupt(decoder, problem) }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: HelperKey.self)
        try c.encode(curl, forKey: HelperKey("curl")); try c.encode(proxyPort, forKey: HelperKey("proxyPort"))
        try c.encode(host, forKey: HelperKey("host")); try c.encode(requests, forKey: HelperKey("requests"))
    }
}

/// `httpsProbe`'s result: one response per request, in order (S9's `LoopbackResponse`: at most 4096 bytes of each body kept
/// in it). The first 64 KiB of each answered request's body (S9b-R2: a longer body is cut there, never refused) is also an
/// out file, `body-<n>` (n from 0), where the engine looks for the expected text (`DeploySmoke.textWindow`).
public struct HTTPSProbeResult: Codable, Sendable, Equatable {
    public let responses: [LoopbackResponse]

    public init(responses: [LoopbackResponse]) { self.responses = responses }

    public init(from decoder: any Decoder) throws {
        let c = try HelperStrict.container(decoder, keys: ["responses"], type: "httpsProbe result")
        responses = try c.decode([LoopbackResponse].self, forKey: HelperKey("responses"))
        guard responses.count <= HelperLimits.LoopbackHTTP.maxRequests else { throw HelperStrict.corrupt(decoder, "more responses than requests") }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: HelperKey.self)
        try c.encode(responses, forKey: HelperKey("responses"))
    }
}

/// The `httpsProbe` op (Plan S Task S9b, spec §6.4.4; B12): one round of a deployed site's smoke requests, each one run of the
/// system curl with a fixed argv (`argv`) through the egress proxy for exactly the site's host, which resolves the name
/// itself and refuses private, link-local and loopback addresses (a DNS-rebinding base never reaches the Mac's services).
/// The profile lets the helper start `/usr/bin/curl` only, connect only to the proxy's port, write only its call dir.
/// `HOME=<call>/home` and `-q`, so no `.curlrc` is read. A redirect is the answer (`--max-redirs 0`), never followed.
/// S9b fix round 1: the body comes on curl's stdout, of which the runner keeps the first 64 KiB and then stops curl
/// (S9b-R2: `--max-filesize` refused a page that said a longer `Content-Length` before writing any of it); the status and
/// `Content-Type` come from the `-D` head.
public enum HTTPSProbeOp {
    /// The body's file and the headers' file of request `n`, under `out/`.
    public static func bodyFile(_ n: Int) -> String { "body-\(n)" }
    static func headersFile(_ n: Int) -> String { "headers-\(n)" }
    /// How much of a body the runner keeps (the rest is never read: curl is stopped), and the engine reads.
    public static let bodyBytes = 65_536
    /// The longest one request's curl run takes in `live`: its own time bounded by the request's longest timeout plus 2 s,
    /// then SIGTERM, 1 s, SIGKILL, and the reap (S9b fix round 1: `HelperLimits.forOp(.httpsProbe)` covers
    /// `maxRequests` of these).
    public static let requestWorstCase: Duration = HelperLimits.LoopbackHTTP.requestTimeout + .seconds(4)

    /// The error of curl's exit 56 (S9b fix round 2: it says no more than that receiving failed): the connection failed, or
    /// the proxy refused the `CONNECT` (the host is not the allowed one, or it resolves to a private, loopback or link-local
    /// address).
    public static let privateHostText = "the connection failed or the egress proxy refused it (the name may not be the allowed host, or may resolve to a private, loopback or link-local address)"

    /// One curl run as the op sees it: its exit status, the start of its standard output (the body), whether the body went
    /// past `bodyBytes` (then curl was stopped there and its exit status says nothing), and how long it took.
    public struct Ran: Sendable, Equatable {
        public var status: Int32
        public var body: Data
        public var cut: Bool
        public var millis: Int
        public init(status: Int32, body: Data, cut: Bool = false, millis: Int = 0) {
            self.status = status; self.body = body; self.cut = cut; self.millis = millis
        }
    }

    /// Runs curl: `(curl, argv after argv[0], environment, call dir) -> Ran`. The helper's is `live`; the in-process test
    /// transport writes the files curl would and answers from a script.
    public typealias Runner = @Sendable (_ curl: String, _ arguments: [String], _ environment: [String: String], _ callDir: String) -> Ran

    /// Whether `host` is a site's host name: lowercase-able letters, digits, `-` and `.` labels, at least one dot, no IP
    /// literal (no wildcard, port, user or path).
    public static func isSiteHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.utf8.count <= 253, host.contains("."), !host.hasPrefix("."), !host.hasSuffix("."),
              DomainMatcher.isHostName(host), !DomainMatcher.isIPLiteral(host) else { return false }
        return !host.split(separator: ".").allSatisfy { $0.allSatisfy(\.isNumber) }
    }

    /// The fixed argv after `argv[0]` (spec §6.4.4; S9b fix round 1) for request `n`: `-q -sS --globoff --proto =https
    /// --max-redirs 0 --max-time <s> --proxy http://127.0.0.1:<p> --noproxy "" (-X <method> | --head)
    /// [-H "Content-Type: application/json" --data-binary @<call>/body-<n>] -D <call>/out/headers-<n> https://<host><path>`.
    /// The body goes to stdout (the runner keeps its first `bodyBytes`). `HEAD` is `--head` (with `-X HEAD` curl waits for
    /// the body a `Content-Length` promises); `--globoff`, so `[]{}` in a path are sent as they are; a request with no body
    /// sends none, and one with a body sends it as JSON (`--data-binary` alone says form-urlencoded).
    public static func argv(_ args: HTTPSProbeArgs, request: LoopbackRequest, index n: Int, callDir: String) -> [String] {
        let seconds = max(1, (request.timeoutMs + 999) / 1000)
        var out = ["-q", "-sS", "--globoff", "--proto", "=https", "--max-redirs", "0", "--max-time", String(seconds),
                   "--proxy", "http://127.0.0.1:\(args.proxyPort)", "--noproxy", ""]
        out += request.method == "HEAD" ? ["--head"] : ["-X", request.method]
        // S9b fix round 2: never a body with `--head` (curl's exit 2); `LoopbackRequest.problem` refuses one anyway.
        if request.body != nil, request.method != "HEAD" { out += ["-H", "Content-Type: application/json", "--data-binary", "@\(callDir)/body-\(n)"] }
        out += ["-D", "\(callDir)/out/\(headersFile(n))", "https://\(args.host)\(request.path)"]
        return out
    }

    /// The helper's curl runner: `Spawn.start` in its own group, its stdout read until it ends or `bodyBytes` + 1 bytes came
    /// (then the group is stopped: SIGTERM, 1 s, SIGKILL; `cut`, and the first `bodyBytes` kept), its time bounded by the
    /// request's longest plus 2 s (then stopped the same way: exit 28, timed out). Its stderr is dropped.
    public static let live: Runner = { curl, arguments, environment, callDir in
        let started = AwakeTime.uptime()
        let deadline = started + Spawn.seconds(HelperLimits.LoopbackHTTP.requestTimeout + .seconds(2))
        func millis() -> Int { Int(((AwakeTime.uptime() - started) * 1000).rounded()) }
        let pipe: (read: Int32, write: Int32)
        do { pipe = try Spawn.pipePair() } catch { return Ran(status: -1, body: Data()) }
        let child: Spawn.Child
        do {
            child = try Spawn.start(curl, arguments, cwd: URL(fileURLWithPath: callDir, isDirectory: true), env: environment,
                                    stdout: .descriptor(pipe.write), stderr: .null)
        } catch {
            close(pipe.read); close(pipe.write)
            return Ran(status: -1, body: Data())
        }
        close(pipe.write)
        defer { close(pipe.read) }
        let (body, ended) = readCapped(pipe.read, cap: bodyBytes + 1, deadline: deadline)
        if body.count > bodyBytes {
            child.stop(grace: 1)
            return Ran(status: 0, body: body.prefix(bodyBytes), cut: true, millis: millis())
        }
        // The output ended (or the time ran out): wait for the exit until the deadline, else stop it as timed out.
        while ended, child.exitStatus() == nil, AwakeTime.uptime() < deadline { usleep(10_000) }
        guard let status = child.exitStatus() else {
            child.stop(grace: 1)
            return Ran(status: 28, body: body, millis: millis())
        }
        return Ran(status: status, body: body, millis: millis())
    }

    /// Reads `fd` until end of file, `cap` bytes, or `deadline` (awake time). Returns what was read and whether the end of
    /// file (or a read error) came first.
    static func readCapped(_ fd: Int32, cap: Int, deadline: TimeInterval) -> (Data, ended: Bool) {
        var out = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while out.count < cap {
            let left = deadline - AwakeTime.uptime()
            if left <= 0 { return (out, false) }
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&p, 1, Int32(min(left * 1000, 1000).rounded(.up)))
            if ready < 0 { if errno == EINTR { continue }; return (out, true) }
            if ready == 0 { continue }
            let n = Foundation.read(fd, &buffer, min(buffer.count, cap - out.count))
            if n < 0 { if errno == EINTR || errno == EAGAIN { continue }; return (out, true) }
            if n == 0 { return (out, true) }
            out.append(contentsOf: buffer[0..<n])
        }
        return (out, false)
    }

    /// Every request of the round, in order. The result and the out files it lists (`body-<n>` of each answered request).
    static func run(_ args: HTTPSProbeArgs, callDir: String, runner: Runner = live) -> (HelperResult<HTTPSProbeResult>, [HelperOutFile]) {
        if let problem = args.problem { return (.refused(HelperRefusal(code: HelperRefusal.badRequest, detail: problem)), []) }
        for request in args.requests {
            if let problem = request.problem { return (.refused(HelperRefusal(code: HelperRefusal.badRequest, detail: problem)), []) }
        }
        let environment = HelperEnv.make(callDir: callDir)
        var responses: [LoopbackResponse] = []
        var files: [HelperOutFile] = []
        for (n, request) in args.requests.enumerated() {
            if let body = request.body {
                guard write(Data(body.utf8), to: "\(callDir)/body-\(n)") else {
                    responses.append(LoopbackResponse(status: nil, contentType: nil, bodyPrefix: "", millis: 0, error: "the request body could not be written"))
                    continue
                }
            }
            var ran = runner(args.curl, argv(args, request: request, index: n, callDir: callDir), environment, callDir)
            // At most `bodyBytes` kept, whatever the runner gave (the test runner gives a whole body).
            if ran.body.count > bodyBytes { ran.body = ran.body.prefix(bodyBytes); ran.cut = true }
            // `--head` writes the head on stdout: a HEAD answer has no body.
            if request.method == "HEAD" { ran.body = Data() }
            let (response, body) = answer(ran, headers: read("\(callDir)/out/\(headersFile(n))", max: HelperLimits.LoopbackHTTP.headerBytes))
            unlink("\(callDir)/out/\(headersFile(n))")
            responses.append(response)
            if let body, response.status != nil, write(body, to: "\(callDir)/out/\(bodyFile(n))") {
                files.append(HelperOutFile(name: bodyFile(n), size: body.count, sha256: SHA256.hex(body)))
            }
        }
        return (.ok(HTTPSProbeResult(responses: responses)), files)
    }

    /// One request's response from its curl run: the status and `Content-Type` of the last head (`-D`), the body kept
    /// (`LoopbackHTTP.kept`), the time; an error for no answer (curl's exit named, the proxy's refusal as
    /// `privateHostText`). A body cut at 64 KiB (`cut`: curl stopped there) still answers with its status: the engine looks
    /// for the expected text in its first 64 KiB.
    static func answer(_ ran: Ran, headers: Data?) -> (LoopbackResponse, Data?) {
        let millis = ran.millis
        let head = lastHead(headers)
        let code = head.flatMap { $0.first }.flatMap { line in line.split(separator: " ").dropFirst().first.flatMap { Int($0) } } ?? 0
        let status: Int? = (100...599).contains(code) && (ran.status == 0 || ran.cut) ? code : nil
        guard let status else {
            let error: String
            switch ran.status {
            case 56: error = privateHostText
            case 7: error = "could not connect"
            case 28: error = "timed out"
            case 0: error = "no HTTP answer"
            case -1: error = "curl could not run"
            default: error = "curl failed (exit \(ran.status))"
            }
            return (LoopbackResponse(status: nil, contentType: nil, bodyPrefix: "", millis: millis, error: error), nil)
        }
        let bytes = ran.body
        return (LoopbackResponse(status: status, contentType: contentType(headers), bodyPrefix: LoopbackHTTP.kept(bytes.prefix(HelperLimits.LoopbackHTTP.bodyRead)),
                                 millis: millis, error: nil), bytes)
    }

    /// The lines of the last head in `-D` output that starts with a status line (`HTTP/…`: an interim `1xx` or the proxy's
    /// `200 Connection established` come first; a block of trailers after it is not a head), or nil.
    static func lastHead(_ headers: Data?) -> [Substring]? {
        guard let headers else { return nil }
        let text = String(decoding: headers, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
        let heads = text.components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { PathBytes.hasPrefix($0, "HTTP/") }
        return heads.last.map { $0.split(separator: "\n") }
    }

    /// The `Content-Type` of the last head in `-D` output (`lastHead`), one line of at most `headerValueBytes / 4`
    /// characters, so at most `headerValueBytes` UTF-8 bytes (the result decoder's cap; S9b fix round 2, as `LoopbackHTTP`).
    static func contentType(_ headers: Data?) -> String? {
        guard let last = lastHead(headers) else { return nil }
        for line in last.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            if line[..<colon].trimmingCharacters(in: .whitespaces).lowercased() == "content-type" {
                return HelperStrict.oneLine(line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces),
                                            max: HelperLimits.LoopbackHTTP.headerValueBytes / 4)
            }
        }
        return nil
    }

    /// At most `max` bytes of the regular file at `path` (never through a link), or nil.
    static func read(_ path: String, max: Int) -> Data? {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        var out = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while out.count < max {
            let n = Foundation.read(fd, &buffer, min(buffer.count, max - out.count))
            if n < 0 { if errno == EINTR { continue }; return nil }
            if n == 0 { break }
            out.append(contentsOf: buffer[0..<n])
        }
        return out
    }

    /// Writes `data` to a new file at `path` (exclusively, never through a link).
    static func write(_ data: Data, to path: String) -> Bool {
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return data.withUnsafeBytes { Spawn.writeAll(fd, $0) } == 0
    }
}
