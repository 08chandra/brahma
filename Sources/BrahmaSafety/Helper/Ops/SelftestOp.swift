import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// One probe of `selftest` (Plan S Task S8): what the helper tries under its own sandbox. A path is an engine-computed
/// absolute path, or a path relative to the call dir made of `SafeFS.components` names (the helper re-validates both).
public enum SelftestProbe: Codable, Sendable, Hashable {
    /// Open the path for reading and read a byte.
    case read(String)
    /// Create the path (exclusively, never through a link), write a byte, remove it again.
    case write(String)
    /// Connect to `127.0.0.1:<port>` over TCP.
    case connect(UInt16)
    /// Run the program at the path (no arguments, 2 s).
    case exec(String)

    /// The probe's key in `SelftestResult.verdicts`: `read:<path>`, `write:<path>`, `connect:<port>`, `exec:<path>` (the path
    /// as given).
    public var key: String {
        switch self {
        case .read(let p): "read:\(p)"
        case .write(let p): "write:\(p)"
        case .connect(let port): "connect:\(port)"
        case .exec(let p): "exec:\(p)"
        }
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: HelperKey.self)
        let keys = c.allKeys.map(\.stringValue)
        guard keys.count == 1, let key = keys.first else { throw HelperStrict.corrupt(decoder, "a probe has exactly one key, not \(keys.sorted())") }
        switch key {
        case "read": self = .read(try HelperStrict.string(c, key, max: HelperLimits.pathBytes))
        case "write": self = .write(try HelperStrict.string(c, key, max: HelperLimits.pathBytes))
        case "exec": self = .exec(try HelperStrict.string(c, key, max: HelperLimits.pathBytes))
        case "connect": self = .connect(try c.decode(UInt16.self, forKey: HelperKey(key)))
        default: throw HelperStrict.corrupt(decoder, "no probe is called \(HelperStrict.oneLine(key, max: 32))")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: HelperKey.self)
        switch self {
        case .read(let p): try c.encode(p, forKey: HelperKey("read"))
        case .write(let p): try c.encode(p, forKey: HelperKey("write"))
        case .connect(let port): try c.encode(port, forKey: HelperKey("connect"))
        case .exec(let p): try c.encode(p, forKey: HelperKey("exec"))
        }
    }
}

/// `selftest`'s args: at most `SelftestOp.maxProbes` probes.
public struct SelftestArgs: Codable, Sendable {
    public let probes: [SelftestProbe]

    public init(probes: [SelftestProbe]) { self.probes = probes }

    public init(from decoder: any Decoder) throws {
        let c = try HelperStrict.container(decoder, keys: ["probes"], type: "selftest request")
        probes = try c.decode([SelftestProbe].self, forKey: HelperKey("probes"))
        guard probes.count <= SelftestOp.maxProbes else { throw HelperStrict.corrupt(decoder, "more than \(SelftestOp.maxProbes) probes") }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: HelperKey.self)
        try c.encode(probes, forKey: HelperKey("probes"))
    }
}

/// `selftest`'s result: each probe's key → `allowed`, `denied` (the sandbox refused it: `EPERM`/`EACCES`), or `error: <why>`
/// (anything else, such as a missing file). A caller asserting a denial requires exactly `denied`, so an error never passes
/// for one.
public struct SelftestResult: Codable, Sendable, Equatable {
    public static let allowed = "allowed"
    public static let denied = "denied"

    public let verdicts: [String: String]

    public init(verdicts: [String: String]) { self.verdicts = verdicts }

    public init(from decoder: any Decoder) throws {
        let c = try HelperStrict.container(decoder, keys: ["verdicts"], type: "selftest result")
        verdicts = try c.decode([String: String].self, forKey: HelperKey("verdicts"))
        guard verdicts.count <= SelftestOp.maxProbes else { throw HelperStrict.corrupt(decoder, "more verdicts than probes") }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: HelperKey.self)
        try c.encode(verdicts, forKey: HelperKey("verdicts"))
    }
}

/// The `selftest` op (spec §6.4.4: subject `.engine`, readable and writable the call dir, no network or one test port, 5 s):
/// the doctor's and the canary's (S16) probe of the helper sandbox, and the live tests'. It runs each probe in turn and says
/// what the sandbox did; it never reads or returns the bytes it touched.
enum SelftestOp {
    static let maxProbes = 64

    static func run(_ args: SelftestArgs, callDir: String) -> HelperResult<SelftestResult> {
        var verdicts: [String: String] = [:]
        for probe in args.probes {
            switch probe {
            case .read(let raw), .write(let raw), .exec(let raw):
                switch HelperServer.path(raw, callDir: callDir) {
                case .deny(let why): return .refused(HelperRefusal(code: HelperRefusal.badPath, detail: why))
                case .allow(let path, _):
                    if case .read = probe { verdicts[probe.key] = read(path) }
                    else if case .write = probe { verdicts[probe.key] = write(path) }
                    else { verdicts[probe.key] = exec(path, callDir: callDir) }
                }
            case .connect(let port):
                verdicts[probe.key] = connectProbe(port)
            }
        }
        return .ok(SelftestResult(verdicts: verdicts))
    }

    /// The verdict for an errno: the sandbox's refusals are `EPERM` and `EACCES`.
    static func verdict(errno err: Int32) -> String {
        err == EPERM || err == EACCES ? SelftestResult.denied : "error: \(String(cString: strerror(err)))"
    }

    static func read(_ path: String) -> String {
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return verdict(errno: errno) }
        defer { close(fd) }
        var byte: UInt8 = 0
        let n = Foundation.read(fd, &byte, 1)
        if n < 0, errno != EISDIR { return verdict(errno: errno) }
        return SelftestResult.allowed
    }

    static func write(_ path: String) -> String {
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return verdict(errno: errno) }
        var byte: UInt8 = 0x2E
        let n = Foundation.write(fd, &byte, 1)
        let err = errno
        close(fd)
        unlink(path)
        return n == 1 ? SelftestResult.allowed : verdict(errno: err)
    }

    static func connectProbe(_ port: UInt16) -> String {
        #if canImport(Darwin)
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        #else
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #endif
        guard fd >= 0 else { return verdict(errno: errno) }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let r = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        // A refused connection reached the network stack: the sandbox let it out (nobody listens there).
        if r == 0 || errno == ECONNREFUSED { return SelftestResult.allowed }
        return verdict(errno: errno)
    }

    static func exec(_ path: String, callDir: String) -> String {
        do {
            let out = try Spawn.run(path, [], cwd: URL(fileURLWithPath: callDir), env: ["PATH": "/usr/bin:/bin"],
                                    timeout: .seconds(2), outputCap: 0)
            return out.status >= 0 ? SelftestResult.allowed : "error: its exit status was lost"
        } catch {
            let text = "\(error)"
            if text == String(cString: strerror(EPERM)) || text == String(cString: strerror(EACCES)) { return SelftestResult.denied }
            return "error: \(HelperStrict.oneLine(text, max: 120))"
        }
    }
}
