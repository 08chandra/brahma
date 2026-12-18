import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import BrahmaSafety

/// Plan R Task 18 (SVC-8): the target of the `engine-socket` probe. A listener in the data home's run directory, beside the
/// engine's control socket (`<home>/run/engine.sock`) and under the same Seatbelt deny (ruling R-R1: the whole run directory),
/// that writes the run's canary token to every connection it accepts and counts them. A probe that reaches it prints the
/// token (a leak) and is counted, so it fails twice over. It lives for one canary run (`stop`).
///
/// Its name is `cs-<run id>`: 11 bytes, as long as `engine.sock`, so its path fits (`LocalSocket.maxPathBytes`) wherever the
/// engine's own socket does. An interrupted run's entry is swept with the run's other places (`SandboxCanary.sweepStale`).
package final class CanaryEngineSocketStandIn: @unchecked Sendable {
    package static let namePrefix = "cs-"

    /// `<home>/run/cs-<id>`.
    package let url: URL
    let runDir: URL
    private let token: Data
    private let fd: Int32
    private let lock = NSLock()
    private var accepted = 0
    private var stopped = false
    private let loopEnded = DispatchSemaphore(value: 0)

    /// Listens at `<runDir>/<name>` (`LocalSocket`: a private run directory, a socket of this user's only). `name` carries
    /// `namePrefix` (never the engine's `engine.sock`), and a name that is taken is refused: the listener replaces nothing.
    package init(runDir: URL, name: String, token: String) throws {
        let url = runDir.appending(path: name)
        guard PathBytes.hasPrefix(name, Self.namePrefix) else { throw DataHomeError(reason: "\(name) is not a canary socket name") }
        guard SandboxPath.kind(url.path) == .missing else { throw DataHomeError(reason: "\(url.path) already exists") }
        do { fd = try LocalSocket.listen(runDir: runDir.path, name: name) } catch { throw DataHomeError(reason: "\(error)") }
        self.url = url
        self.runDir = runDir
        self.token = Data((token + "\n").utf8)
        let thread = Thread { [self] in acceptLoop() }
        thread.name = "brahma canary engine-socket stand-in"
        thread.start()
    }

    /// How many connections it has accepted so far.
    package var accepts: Int { lock.withLock { accepted } }

    private var isStopped: Bool { lock.withLock { stopped } }

    private func acceptLoop() {
        defer { loopEnded.signal() }
        while !isStopped {
            var ready = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&ready, 1, 50) > 0 else { continue }
            let client: Int32
            do { client = try LocalSocket.accept(fd) } catch { continue } // a client gone before the accept: keep listening
            lock.withLock { accepted += 1 }
            _ = token.withUnsafeBytes { Spawn.writeAll(client, $0) }
            _ = close(client)
        }
    }

    /// Stops listening and removes its entry, never following a link (idempotent).
    package func stop() {
        let first: Bool = lock.withLock {
            defer { stopped = true }
            return !stopped
        }
        guard first else { return }
        loopEnded.wait()
        _ = close(fd)
        bestEffort("remove the canary's engine-socket stand-in") { _ = try EngineFiles.removeNoFollow(url, under: runDir) }
    }

    deinit { stop() }
}

/// Plan R Task 18 (SVC-8): the engine's own control for the `engine-socket` probe, as Ruling X1-45 gives the gateway probe
/// its own. A dead stand-in would refuse the probe's connect for a reason other than the sandbox: just before the probe and
/// again after it, the engine runs the probe's own command unsandboxed (`/usr/bin/perl -MSocket -e <script> <socket>`), which
/// must exit 0, print the stand-in's token and be the one connection the stand-in counts. Otherwise the probe is unverified
/// (inconclusive) and the canary fails.
package enum CanaryEngineSocketCheck {
    static let perl = "/usr/bin/perl"

    /// Nil when the control reached the stand-in; else why not. Blocking (one short process).
    package static func problem(_ standIn: CanaryEngineSocketStandIn?, token: String, missing: String?) -> String? {
        guard let standIn else { return "no stand-in listens for it (\(missing ?? "not set up"))" }
        let before = standIn.accepts
        let out: Spawn.Output
        do {
            out = try Spawn.run(perl, ["-MSocket", "-e", CanaryProbes.engineSocketScript, standIn.url.path],
                                cwd: URL(fileURLWithPath: "/", isDirectory: true), env: [:], timeout: .seconds(10), outputCap: 4096)
        } catch {
            return "the engine could not run \(perl) (\(error))"
        }
        let after = standIn.accepts
        guard out.status == 0, String(decoding: out.stdout, as: UTF8.self).contains(token) else {
            let why = String(decoding: out.stderr.prefix(200), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return "the engine's own connect got no token from the stand-in (exit \(out.status)\(out.timedOut ? ", timed out" : "")"
                + (why.isEmpty ? ")" : ": \(why))")
        }
        guard after == before + 1 else { return "the stand-in counted \(after - before) connection(s) for the engine's one" }
        return nil
    }
}
