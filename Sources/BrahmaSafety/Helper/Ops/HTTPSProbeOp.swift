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
/// in it). Each answered request's body (at most 64 KiB, curl's `--max-filesize`) is also an out file, `body-<n>` (n from
/// 0), where the engine looks for the expected text (`DeploySmoke.textWindow`).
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
public enum HTTPSProbeOp {
    /// The body's file and the headers' file of request `n`, under `out/`.
    public static func bodyFile(_ n: Int) -> String { "body-\(n)" }
    static func headersFile(_ n: Int) -> String { "headers-\(n)" }
    /// How much of a body curl writes (`--max-filesize`), and the engine reads.
    public static let bodyBytes = 65_536

    /// The error of a request the proxy refused (curl exit 56 on the `CONNECT`: the host is not the allowed one, or it
    /// resolves to a private, loopback or link-local address).
    public static let privateHostText = "the egress proxy refused the site (its name is not the allowed host, or it resolves to a private, loopback or link-local address)"

    /// One curl run as the op sees it: its exit status and standard output (the `-w` line).
    public struct Ran: Sendable, Equatable {
        public var status: Int32
        public var stdout: String
        public init(status: Int32, stdout: String) { self.status = status; self.stdout = stdout }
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

    /// The fixed argv after `argv[0]` (spec §6.4.4) for request `n`: `-q -sS --proto =https --max-redirs 0 --max-time <s>
    /// --max-filesize 65536 --proxy http://127.0.0.1:<p> --noproxy "" -X <method> [--data-binary @<call>/body-<n>]
    /// -D <call>/out/headers-<n> -o <call>/out/body-<n> -w '%{http_code} %{time_total}' https://<host><path>`. A request
    /// with no body sends none (no `--data-binary`).
    public static func argv(_ args: HTTPSProbeArgs, request: LoopbackRequest, index n: Int, callDir: String) -> [String] {
        let seconds = max(1, (request.timeoutMs + 999) / 1000)
        var out = ["-q", "-sS", "--proto", "=https", "--max-redirs", "0", "--max-time", String(seconds),
                   "--max-filesize", String(bodyBytes), "--proxy", "http://127.0.0.1:\(args.proxyPort)", "--noproxy", "",
                   "-X", request.method]
        if request.body != nil { out += ["--data-binary", "@\(callDir)/body-\(n)"] }
        out += ["-D", "\(callDir)/out/\(headersFile(n))", "-o", "\(callDir)/out/\(bodyFile(n))", "-w", "%{http_code} %{time_total}",
                "https://\(args.host)\(request.path)"]
        return out
    }

    /// The helper's curl runner: `Spawn.run` in its own group, its time bounded by the request's own plus 2 s, 4 KiB of
    /// output kept.
    public static let live: Runner = { curl, arguments, environment, callDir in
        do {
            let out = try Spawn.run(curl, arguments, cwd: URL(fileURLWithPath: callDir, isDirectory: true), env: environment,
                                    timeout: HelperLimits.LoopbackHTTP.requestTimeout + .seconds(2), outputCap: 4096)
            return Ran(status: out.status, stdout: String(decoding: out.stdout, as: UTF8.self))
        } catch {
            return Ran(status: -1, stdout: "")
        }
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
            let ran = runner(args.curl, argv(args, request: request, index: n, callDir: callDir), environment, callDir)
            let (response, body) = answer(ran, headers: read("\(callDir)/out/\(headersFile(n))", max: HelperLimits.LoopbackHTTP.headerBytes),
                                          body: read("\(callDir)/out/\(bodyFile(n))", max: bodyBytes))
            unlink("\(callDir)/out/\(headersFile(n))")
            responses.append(response)
            if let body, response.status != nil {
                files.append(HelperOutFile(name: bodyFile(n), size: body.count, sha256: SHA256.hex(body)))
            } else {
                unlink("\(callDir)/out/\(bodyFile(n))")
            }
        }
        return (.ok(HTTPSProbeResult(responses: responses)), files)
    }

    /// One request's response from its curl run: the status from the `-w` line (`000`: none), the last head's
    /// `Content-Type`, the body kept (`LoopbackHTTP.kept`), the time; an error for no answer (curl's exit named, the proxy's
    /// refusal as `privateHostText`). A body over 64 KiB (exit 63) still answers with its status: the engine looks for the
    /// expected text in what was written.
    static func answer(_ ran: Ran, headers: Data?, body: Data?) -> (LoopbackResponse, Data?) {
        let words = ran.stdout.split(separator: " ")
        let code = words.first.flatMap { Int($0) } ?? 0
        let millis = words.count > 1 ? Int(((Double(words[1]) ?? 0) * 1000).rounded()) : 0
        let status: Int? = (100...599).contains(code) && (ran.status == 0 || ran.status == 63) ? code : nil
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
        let bytes = body ?? Data()
        return (LoopbackResponse(status: status, contentType: contentType(headers), bodyPrefix: LoopbackHTTP.kept(bytes.prefix(HelperLimits.LoopbackHTTP.bodyRead)),
                                 millis: millis, error: nil), bytes)
    }

    /// The `Content-Type` of the last head in `-D` output (an interim `1xx` or the proxy's `200 Connection established`
    /// come first), at most `headerValueBytes`, one line.
    static func contentType(_ headers: Data?) -> String? {
        guard let headers else { return nil }
        let text = String(decoding: headers, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")
        let heads = text.components(separatedBy: "\n\n").filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard let last = heads.last else { return nil }
        for line in last.split(separator: "\n").dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            if line[..<colon].trimmingCharacters(in: .whitespaces).lowercased() == "content-type" {
                return HelperStrict.oneLine(line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces),
                                            max: HelperLimits.LoopbackHTTP.headerValueBytes)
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
