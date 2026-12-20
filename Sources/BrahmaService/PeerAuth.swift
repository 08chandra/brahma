import Foundation
import BrahmaCore
import BrahmaEngineClient

/// Who is at the other end of a connection, read once (`PeerInspecting`).
public struct PeerIdentity: Equatable, Sendable {
    public var uid: uid_t
    public var pid: pid_t
    /// The pid's version from the audit token (0 off Darwin): a recycled pid has another.
    public var pidVersion: Int32

    public init(uid: uid_t, pid: pid_t, pidVersion: Int32) {
        self.uid = uid
        self.pid = pid
        self.pidVersion = pidVersion
    }
}

/// Reads a connection's peer (Plan R Task 15; the SVC-4 security review). On macOS the peer's pid follows the last process
/// that did I/O on its socket, so the service reads it **once, at `Hello`**, and keeps that reading for the connection:
/// the turn-leader check and (Task 16) a suspend are keyed by it, and nothing re-reads it. One read gives the uid and the
/// audit token's pid with its version (`LocalSocket.peer(of:)`); nil when it cannot be read (the connection is refused). The
/// service records that pid's start time (`ProcessTable`, on Linux from `/proc/<pid>/stat`, where the version is 0) and its
/// ancestry with it, and refuses every later request once the pid's start time differs (`PeerAuth.samePeer`).
public protocol PeerInspecting: Sendable {
    func identity(fd: Int32) -> PeerIdentity?
}

/// The kernel's reading (`LocalSocket.peer(of:)`: `getpeereid` and `LOCAL_PEERTOKEN`).
public struct SystemPeerInspector: PeerInspecting {
    public init() {}

    public func identity(fd: Int32) -> PeerIdentity? {
        do throws(LocalSocketError) {
            let peer = try LocalSocket.peer(of: fd)
            return PeerIdentity(uid: uid_t(peer.uid), pid: peer.pid, pidVersion: peer.pidVersion)
        } catch {
            return nil
        }
    }
}

/// The service's authorization of one request (spec §6.4.4, D-R11 items 3–5, and ruling 12's table, `RequestPolicy`). In order:
/// 1. the client's role may send it (`Row.roles`);
/// 2. the peer uid is the service's (item 3: read from the socket when the connection is accepted, checked at its `Hello`);
/// 3. for a request that needs a proof, the peer read at `Hello` does not descend from a running turn's leader (item 4;
///    the leaders unreadable: refused, fail closed);
/// 4. the owner proof verifies (item 5) over the connection's nonce, with the owner key whose hash the owner-key store holds;
/// 5. the build-mismatch column, then the state's column (unhealthy, suspended).
package enum PeerAuth {
    package enum Verdict: Equatable, Sendable {
        case serve
        /// Served under a suspend rule the handler applies (`stacks`, `sameHolderOnly`, `deferredUntilResume`, `renewalOnly`).
        case serveUnder(RequestPolicy.Allowance)
        case refuse(WireError)
        /// Dropped without an answer.
        case ignore
        /// Answered `Ack` at once: no engine runs to act on it.
        case acknowledgeAtOnce
    }

    /// Whether the proof check passed (`proofOK`) and the turn-leader check passed (`notUnderTurn`) are computed by the
    /// caller only for rows that need a proof; for the others they are not read.
    /// `hasProof`: whether the request carries a proof at all; one that needs a proof and has none is refused before anything
    /// is read (SVC-5 review fix 3).
    package static func decide(row: RequestPolicy.Row, role: ClientRole, state: ServiceState, buildMismatch: Bool, hasProof: Bool,
                               notUnderTurn: () -> Result<Void, WireError>, proofOK: () -> Bool) -> Verdict {
        guard row.roles.contains(role) else { return .refuse(.refused("a \(role.rawValue) client can't send that")) }
        if row.proof == .required {
            guard hasProof else { return .refuse(.ownerProofRequired) }
            if case .failure(let refusal) = notUnderTurn() { return .refuse(refusal) }
            guard proofOK() else { return .refuse(.ownerProofRequired) }
        }
        if buildMismatch, let verdict = verdict(row.underBuildMismatch, state: state, mismatch: true) { return verdict }
        if state.isUnhealthy, let verdict = verdict(row.whenUnhealthy, state: state, mismatch: false) { return verdict }
        if case .suspended = state, let verdict = verdict(row.whileSuspended, state: state, mismatch: false) { return verdict }
        return .serve
    }

    /// The verdict an allowance gives; nil for `served` and `notCompared` (the next column decides).
    private static func verdict(_ allowance: RequestPolicy.Allowance, state: ServiceState, mismatch: Bool) -> Verdict? {
        switch allowance {
        case .served, .notCompared: nil
        case .refused: .refuse(.refused(mismatch ? "the engine is another build; restart it on this build first"
                                                 : "not while the engine is \(LogField.caseName(state))"))
        case .ignored: .ignore
        case .acknowledgedAtOnce: .acknowledgeAtOnce
        case .stacks, .sameHolderOnly, .deferredUntilResume, .renewalOnly: .serveUnder(allowance)
        }
    }

    /// The SVC-5 security re-check (a): the peer read at `Hello` is still that process: its start time then (`Greeted.start`)
    /// is still the pid's. A pid that exited and was reused, or a writer that forked and exited, fails.
    package static func samePeer(_ peer: PeerIdentity, start: Double, now: (pid_t) -> Double?) -> Result<Void, WireError> {
        now(peer.pid) == start ? .success(()) : .failure(.refused("the process that connected is gone"))
    }

    /// Item 4: neither the ancestry snapshotted at `Hello` nor today's (the backstop) holds a running turn's leader. `leaders`
    /// throws when they cannot be read: refused (fail closed).
    package static func notUnderTurn(peerPid: pid_t, helloAncestors: [Int32], leaders: () throws -> Set<Int32>) -> Result<Void, WireError> {
        let running: Set<Int32>
        do { running = try leaders() } catch {
            return .failure(.refused("the engine can't read which agent turns are running, so it refuses owner requests for now"))
        }
        for chain in [helloAncestors, ProcessAncestry.chain(of: peerPid)] {
            if let why = OwnerShellGuard.refusal(environment: [:], ancestors: chain, runningTurnPids: running) {
                return .failure(.refused(why))
            }
        }
        return .success(())
    }

    /// Item 5: the request's proof over `nonce`, with `key` (nil: no verified owner key, so no proof can pass).
    package static func proofOK(_ envelope: Envelope, nonce: Data, key: Data?) -> Bool {
        guard let key, let text = envelope.proof, let proof = Data(base64Encoded: text) else { return false }
        let body: Data
        do { body = try Envelope.canonicalBytes(envelope.body) } catch { return false }
        return OwnerProof.verify(proof: proof, key: key, nonce: nonce, type: envelope.type, id: envelope.id, body: body)
    }
}
