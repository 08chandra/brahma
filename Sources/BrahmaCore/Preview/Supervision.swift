import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// The helpers that supervise preview servers: their logs, their ports, the probes that tell whether one is up and where it
// listens, and the table of processes the engine started.

/// A preview's log (`EngineLayout.previewLog(name:)`): agent-controlled text, appended by the engine (the server's output
/// reaches it through a pipe the engine reads; no preview policy writes the logs directory). Every open is a descriptor walk
/// from the workspace (`EngineFiles.openFileNoFollow`: `.brahma`, `preview` and `logs` each opened with `O_NOFOLLOW`, never
/// created), then the log itself with `O_NOFOLLOW`, and only a regular file with a single link that this user owns is read
/// or rewritten: a link planted anywhere on the way, or a second hard link, is refused and its target left alone.
public enum PreviewLog {
    /// Past this size the log is trimmed (5 MB) …
    public static let cap = 5_242_880
    /// … to its last 1 MB, from the first whole line in it.
    public static let keep = 1_048_576
    static let trimmedMarker = "[earlier output trimmed]\n"
    /// How much of the end of a log `tail` reads.
    static let tailWindow = 65_536

    /// A file of surface `name` in the logs folder, by extension: `log` (the server's log), `out` (a one-shot's sealed output),
    /// `-openapi.json` (a backend's OpenAPI copy). The one place the folder's path is spelled beside `EngineLayout.previewLogs`.
    static func relative(_ name: String, ext: String = "log") -> String { ".brahma/preview/logs/\(name).\(ext)" }

    /// Trims surface `name`'s log in place (same file, so the engine's open appender keeps writing to it) when it is over
    /// `cap`. A missing log is fine; a link on the way, a hard-linked or foreign file throws `UnsafeEngineFile`.
    public static func trimIfNeeded(_ l: EngineLayout, name: String) throws {
        guard let fd = try EngineFiles.openFileNoFollow(under: l.workspace, relative(name), flags: O_RDWR) else { return }
        defer { close(fd) }
        let shown = l.previewLog(name: name).path
        var st = stat()
        guard fstat(fd, &st) == 0 else { throw UnsafeEngineFile(path: shown, problem: "cannot be inspected") }
        let size = Int(st.st_size)
        guard size > cap else { return }
        var tail = try read(fd, offset: size - keep, count: keep, path: shown)
        if let newline = tail.firstIndex(of: 10) { tail = tail[tail.index(after: newline)...] }
        let kept = Data(trimmedMarker.utf8) + tail
        // Rewritten from the start, then cut: what is appended meanwhile may be lost, never anything else kept.
        let written = kept.withUnsafeBytes { pwrite(fd, $0.baseAddress, kept.count, 0) }
        guard written == kept.count, ftruncate(fd, off_t(kept.count)) == 0 else {
            throw UnsafeEngineFile(path: shown, problem: "could not be trimmed (\(String(cString: strerror(errno))))")
        }
    }

    /// The last `lines` lines of surface `name`'s log (from its last 64 KB), without their newlines; empty when it is
    /// missing or refused (a link on the way, a hard-linked or foreign file). Agent-controlled text: quote or flatten it.
    public static func tail(_ l: EngineLayout, name: String, lines: Int) -> [String] {
        tail(l, relative: relative(name), shown: l.previewLog(name: name).path, lines: lines)
    }

    /// The same for a one-shot preview's sealed output (`EngineLayout.previewOutput`, the CLI demo; Plan 4a Task 8b).
    public static func outputTail(_ l: EngineLayout, name: String, lines: Int) -> [String] {
        tail(l, relative: relative(name, ext: "out"), shown: l.previewOutput(name: name).path, lines: lines)
    }

    /// The engine's OpenAPI copy of backend `name` (`EngineLayout.previewOpenAPI`), read whole through the same walk: a regular
    /// file of at most `maxBytes`, else nil (missing, a link on the way, hard-linked, foreign or too large). Agent-authored
    /// content: the app parses it under `RendererCaps.parse` and shows it with `Text(verbatim:)`.
    public static func openAPICopy(_ l: EngineLayout, name: String, maxBytes: Int) -> Data? {
        guard maxBytes > 0,
              let fd = try? EngineFiles.openFileNoFollow(under: l.workspace, relative("\(name)-openapi", ext: "json"), flags: O_RDONLY)
        else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size <= maxBytes else { return nil }
        return try? read(fd, offset: 0, count: Int(st.st_size), path: l.previewOpenAPI(name: name).path)
    }

    private static func tail(_ l: EngineLayout, relative: String, shown: String, lines: Int) -> [String] {
        guard lines > 0, let fd = try? EngineFiles.openFileNoFollow(under: l.workspace, relative, flags: O_RDONLY) else { return [] }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { return [] }
        let size = Int(st.st_size)
        let start = max(0, size - tailWindow)
        guard var data = try? read(fd, offset: start, count: size - start, path: shown) else { return [] }
        if start > 0, let newline = data.firstIndex(of: 10) { data = data[data.index(after: newline)...] }
        var all = String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if all.last == "" { all.removeLast() }
        return Array(all.suffix(lines))
    }

    private static func read(_ fd: Int32, offset: Int, count: Int, path: String) throws -> Data {
        var buffer = [UInt8](repeating: 0, count: max(count, 0))
        var done = 0
        while done < count {
            let n = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress! + done, count - done, off_t(offset + done)) }
            if n < 0, errno == EINTR { continue }
            guard n > 0 else {
                if n == 0 { break }
                throw UnsafeEngineFile(path: path, problem: "could not be read (\(String(cString: strerror(errno))))")
            }
            done += n
        }
        return Data(buffer[0..<done])
    }
}

/// Engine-wide preview ports, and the per-surface rule (`port(for:store:)`).
public enum PortAllocator {
    public static let range = 47100...47999

    /// The first port in `range`, not in `excluding`, that `bind(127.0.0.1)` accepts right now.
    public static func allocate(excluding: Set<Int>) throws -> Int {
        for port in range where !excluding.contains(port) && isFree(port) { return port }
        throw WorkError.conflict("no free preview port in \(range.lowerBound)…\(range.upperBound)")
    }

    /// The port a surface starts on.
    /// - A `{port}` surface keeps the port its state records while no other surface records it and it is free or held by
    ///   the surface itself (building, starting or running); otherwise one is allocated, excluding every company's recorded
    ///   `previewState.port`.
    /// - A literal port (in `url`) is returned as it is, unless another surface, of any company, holds it (building,
    ///   starting or running): `"port <p> is used by preview <company>/<name>; use {port} in run and url"`, or the engine
    ///   listens on it (`EngineListeners`, Ruling S9-R1). Every request to it later proves the listener is the preview's own
    ///   (`PortOwnership`).
    public static func port(for surface: PreviewSurface, store: Store) throws -> Int {
        guard let url = surface.url else { throw WorkError.invalid("a web preview needs run and url") }
        let holders = try store.previewPortHolders()
        let others = holders.filter { $0.surfaceId != surface.id }
        if url.contains(LoopbackURL.placeholder) {
            if let mine = holders.first(where: { $0.surfaceId == surface.id }),
               !others.contains(where: { $0.port == mine.port && $0.holds }),
               mine.holds || isFree(mine.port) {
                return mine.port
            }
            return try allocate(excluding: Set(holders.map(\.port)))
        }
        guard let literal = LoopbackURL.resolve(url, port: nil)?.port else { throw LoopbackURL.urlRefusal }
        // Ruling S9-R1: never one of the engine's own listeners (egress proxies, the dev host).
        if EngineListeners.holds(literal) { throw WorkError.conflict(PortOwnership.engines(literal)) }
        if let holder = others.first(where: { $0.port == literal && $0.holds }) {
            throw WorkError.conflict("port \(literal) is used by preview \(holder.companySlug)/\(holder.name); use {port} in run and url")
        }
        return literal
    }

    /// Whether a TCP socket can bind `127.0.0.1:<port>` and, where the machine has IPv6, `[::1]:<port>` (each closed again
    /// at once), so a listener on `::1` or a dual-stack `[::]` is seen too (deferred minor 2).
    static func isFree(_ port: Int) -> Bool {
        guard let p = UInt16(exactly: port) else { return false }
        return bindsIPv4(p) && bindsIPv6(p) != false
    }

    private static func tcpSocket(_ family: Int32) -> Int32 {
        #if canImport(Darwin)
        socket(family, SOCK_STREAM, 0)
        #else
        socket(family, Int32(SOCK_STREAM.rawValue), 0)
        #endif
    }

    private static func bindsIPv4(_ p: UInt16) -> Bool {
        let fd = tcpSocket(AF_INET)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(p.bigEndian)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        return bound == 0
    }

    /// Nil when this machine has no IPv6 loopback (nothing can listen there either).
    private static func bindsIPv6(_ p: UInt16) -> Bool? {
        let fd = tcpSocket(AF_INET6)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var one: Int32 = 1
        _ = setsockopt(fd, Int32(IPPROTO_IPV6), IPV6_V6ONLY, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in6()
        addr.sin6_family = sa_family_t(AF_INET6)
        addr.sin6_port = in_port_t(p.bigEndian)
        addr.sin6_addr = in6addr_loopback
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) }
        }
        if bound == 0 { return true }
        return errno == EADDRNOTAVAIL ? nil : false
    }
}

/// One HTTP request to a preview (or, Task 7, a deployed site). Never throws: what went wrong is `error`.
public protocol HTTPProbing: Sendable {
    func send(method: String, url: URL, body: Data?, timeout: Duration) async -> (status: Int?, contentType: String?, body: Data, error: String?)
}

/// `HTTPProbing` over an ephemeral `URLSession` per request: no cookies, no cache, **no redirect followed** (a 3xx is the
/// answer, so a probe never leaves the URL it was given), at most `maxBody` bytes of the body kept.
public struct URLSessionHTTPProbe: HTTPProbing {
    public static let maxBody = 65_536

    public init() {}

    final class NoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    public func send(method: String, url: URL, body: Data?, timeout: Duration) async -> (status: Int?, contentType: String?, body: Data, error: String?) {
        let seconds = max(0.1, Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = seconds
        config.timeoutIntervalForResource = seconds
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: seconds)
        request.httpMethod = method
        request.httpBody = body
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        do {
            #if canImport(Darwin)
            let (bytes, response) = try await session.bytes(for: request)
            var data = Data()
            for try await byte in bytes {
                if data.count >= Self.maxBody { break }
                data.append(byte)
            }
            #else
            let (whole, response) = try await session.data(for: request)
            let data = whole.prefix(Self.maxBody)
            #endif
            let http = response as? HTTPURLResponse
            return (http?.statusCode, http?.value(forHTTPHeaderField: "Content-Type"), Data(data), http == nil ? "not an HTTP response" : nil)
        } catch {
            return (nil, nil, Data(), (error as? URLError).map { "\($0.code.rawValue): \($0.localizedDescription)" } ?? "\(error)")
        }
    }
}

/// Where a process listens on a port.
public protocol ListenProbing: Sendable {
    /// The addresses something listens on at `port` (`127.0.0.1`, `[::1]`, `*` …); empty when none, or when it cannot tell.
    func listenAddresses(port: Int) -> [String]
    /// Whose listener `port` is, for a preview whose process group is `group` (Ruling S9-R1): asked before every preview
    /// request through the helper. Blocking (`lsof`): call it off the cooperative pool.
    func ownership(port: Int, group: Int32) -> PortOwnership
    /// The same, telling a listener that left the preview's group (`sameRun`: the pid holds the run's sandbox, S9 fix round 2)
    /// apart from another process's. The default ignores `sameRun`.
    func ownership(port: Int, group: Int32, sameRun: @escaping @Sendable (Int32) -> Bool) -> PortOwnership
}

extension ListenProbing {
    public func ownership(port: Int, group: Int32, sameRun: @escaping @Sendable (Int32) -> Bool) -> PortOwnership {
        ownership(port: port, group: group)
    }
}

/// Who listens on a preview's loopback port (Plan S Task S9 fix round 1, Ruling S9-R1). A literal port in a surface's URL is
/// the agent's choice, so before any request goes there the engine proves the listener is the preview's own: every listener
/// on the port belongs to the preview's process group, and one of them is on exactly `127.0.0.1`. Anything else is never
/// `own`: no request is sent (fail closed). S9 fix round 2 (m-a): `*` is never taken as accepting `127.0.0.1` (lsof prints
/// `*` for a v6-only wildcard too); an own-group `*` listener fails at once with the bind message.
public enum PortOwnership: Equatable, Sendable {
    /// Every listener on the port is in the preview's group, and one accepts `127.0.0.1`.
    case own
    /// No listener of the preview's accepts `127.0.0.1` yet, and none of anyone else's is seen; also when it cannot be told
    /// (`lsof` missing or failing): a readiness poll asks again, any other request is refused.
    case notListening
    /// A listener outside the preview's group holds the port (another company's preview, the engine, an owner's service):
    /// the engine-worded reason.
    case foreign(String)

    /// The refusal for a port held outside the preview (`foreign`).
    static func heldElsewhere(_ port: Int) -> String { "port \(port) is held by a process outside the preview; use {port} in run and url" }
    /// The refusal for one of the engine's own listener ports (`EngineListeners`).
    static func engines(_ port: Int) -> String { "port \(port) is one of the engine's own; use {port} in run and url" }
    /// The refusal for a preview's own listener on the wildcard (S9 fix round 2, m-a): the start's bind message.
    static let wildcard = "listens on *; \(bindLoopback)"
    /// What a preview server is asked to bind to (the tail of every bind refusal).
    static let bindLoopback = "bind to 127.0.0.1 (the engine sets HOST and PORT)"
    /// The refusal for a listener outside the group that the preview's own run started (S9 fix round 2): the server
    /// daemonized, so "use {port}" would mislead.
    static let leftGroup = "the server left the preview's process group; run it in the foreground"

    /// The decision over `listeners` (pid and address, as `lsof` lists them; nil when it could not tell) for the group
    /// `group`: a pid whose group cannot be read, the engine's own pid, or a pid of another group is `foreign`; a group that
    /// is no real preview group (≤ 1, or the engine's own) owns nothing. A pid of another group that `leftGroup` says the
    /// preview's own run started (it daemonized) is `foreign` with the "run it in the foreground" reason. Every listener in
    /// the group: one on `*` is `foreign` with the bind message (m-a), one on exactly `127.0.0.1` is `own`.
    static func decide(port: Int, listeners: [(pid: Int32, address: String)]?, group: Int32,
                       groupOf: (Int32) -> Int32? = { let g = getpgid($0); return g < 0 ? nil : g },
                       leftGroup: (Int32) -> Bool = { _ in false }) -> PortOwnership {
        if EngineListeners.holds(port) { return .foreign(engines(port)) }
        guard group > 1, group != getpgrp() else { return .foreign(heldElsewhere(port)) }
        guard let listeners, !listeners.isEmpty else { return .notListening }
        for listener in listeners {
            guard listener.pid != getpid() else { return .foreign(heldElsewhere(port)) }
            guard let g = groupOf(listener.pid), g == group else {
                return .foreign(leftGroup(listener.pid) ? Self.leftGroup : heldElsewhere(port))
            }
        }
        if listeners.contains(where: { $0.address == "*" }) { return .foreign(wildcard) }
        return listeners.contains { $0.address == "127.0.0.1" } ? .own : .notListening
    }

    /// Whether `pid` descends from `leader` (its parent chain, at most 32 steps, reaches it): a server that left the
    /// leader's group with a new session or group but was not reparented. Off Darwin: false.
    static func descends(_ pid: Int32, from leader: Int32) -> Bool {
        #if canImport(Darwin)
        var current = pid
        for _ in 0..<32 {
            guard current > 1, let entry = ProcessTable.entry(current) else { return false }
            if entry.ppid == leader { return true }
            current = entry.ppid
        }
        #endif
        return false
    }
}

/// `ListenProbing` by `lsof -nP -iTCP:<port> -sTCP:LISTEN -Fn` (a bounded engine tool run, `GroupExec`: its own process
/// group, 5 s). Blocking: call it off the cooperative pool where that matters. When lsof is missing or fails the answer is
/// empty (the Seatbelt profile only lets a preview bind its own loopback port anyway).
public struct LsofListenProbe: ListenProbing {
    static let candidates = ["/usr/sbin/lsof", "/usr/bin/lsof"]

    public init() {}

    public func listenAddresses(port: Int) -> [String] {
        guard (1...65535).contains(port), let lsof = Self.candidates.first(where: { access($0, X_OK) == 0 }) else { return [] }
        let result = GroupExec.run(executable: lsof, arguments: ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN", "-Fn"],
                                   environment: ChildEnvironment.make(base: ProcessInfo.processInfo.environment),
                                   output: .capture(cap: 65_536, stderr: false), timeout: 5)
        guard result.launched, result.error == nil else { return [] }
        return Self.parse(String(decoding: result.output, as: UTF8.self))
    }

    /// `lsof -nP -iTCP:<port> -sTCP:LISTEN -Fpn`: every listener's pid and address, then `PortOwnership.decide`. lsof
    /// missing, failing or timing out is "could not tell" (`notListening`): never `own` (fail closed). lsof run as the owner
    /// does not list another user's sockets; such a listener cannot hold `127.0.0.1:<port>` while the preview's own does,
    /// which `own` requires.
    public func ownership(port: Int, group: Int32) -> PortOwnership {
        ownership(port: port, group: group, sameRun: { _ in false })
    }

    /// S9 fix round 2: a listener of another group that descends from the leader, or that `sameRun` says holds the run's
    /// sandbox (a double fork reparented away), left the preview's group: "run it in the foreground".
    public func ownership(port: Int, group: Int32, sameRun: @escaping @Sendable (Int32) -> Bool) -> PortOwnership {
        guard (1...65535).contains(port) else { return .foreign(PortOwnership.heldElsewhere(port)) }
        if EngineListeners.holds(port) { return .foreign(PortOwnership.engines(port)) }
        guard let lsof = Self.candidates.first(where: { access($0, X_OK) == 0 }) else { return .notListening }
        let result = GroupExec.run(executable: lsof, arguments: ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN", "-Fpn"],
                                   environment: ChildEnvironment.make(base: ProcessInfo.processInfo.environment),
                                   output: .capture(cap: 65_536, stderr: false), timeout: 5)
        guard result.launched, result.error == nil else { return PortOwnership.decide(port: port, listeners: nil, group: group) }
        return PortOwnership.decide(port: port, listeners: Self.parseListeners(String(decoding: result.output, as: UTF8.self)), group: group,
                                    leftGroup: { sameRun($0) || PortOwnership.descends($0, from: group) })
    }

    /// The `(pid, address)` of every `n<addr>:<port>` line of `-Fpn` output, under the `p<pid>` line before it. Nil when a
    /// name line has no pid before it or a pid does not parse (the output is not what was asked for).
    static func parseListeners(_ output: String) -> [(pid: Int32, address: String)]? {
        var out: [(pid: Int32, address: String)] = []
        var pid: Int32?
        for line in output.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("p") {
                guard let p = Int32(line.dropFirst()), p > 0 else { return nil }
                pid = p
            } else if line.hasPrefix("n") {
                let name = line.dropFirst()
                guard let pid, let colon = name.lastIndex(of: ":"), colon != name.startIndex else { return nil }
                out.append((pid, String(name[..<colon])))
            }
        }
        return out
    }

    /// The addresses of `n<addr>:<port>` lines (`-F` output), in order, deduplicated.
    static func parse(_ output: String) -> [String] {
        var out: [String] = []
        for line in output.split(whereSeparator: \.isNewline) where line.hasPrefix("n") {
            let name = line.dropFirst()
            guard let colon = name.lastIndex(of: ":"), colon != name.startIndex else { continue }
            let address = String(name[..<colon])
            if !out.contains(address) { out.append(address) }
        }
        return out
    }
}

/// The long-running processes the engine started through `SandboxedRunner.spawn` (previews; Task 7's deploy steps), by pid.
/// Lock-protected. (3a's `ProcessTable` is the process-table snapshot enum, PR-4.)
public final class SpawnedProcesses: @unchecked Sendable {
    private let lock = NSLock()
    private var byPid: [Int32: any SandboxedProcess] = [:]

    public init() {}

    public func insert(_ p: any SandboxedProcess) { lock.withLock { byPid[p.pid] = p } }
    public func process(_ pid: Int32) -> (any SandboxedProcess)? { lock.withLock { byPid[pid] } }
    public func remove(_ pid: Int32) { lock.withLock { _ = byPid.removeValue(forKey: pid) } }
    public var count: Int { lock.withLock { byPid.count } }
    /// Every process, by pid.
    public var all: [any SandboxedProcess] { lock.withLock { byPid.sorted { $0.key < $1.key }.map(\.value) } }
}
