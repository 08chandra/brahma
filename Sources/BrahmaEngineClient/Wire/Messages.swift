import Foundation

/// Who is connecting (Plan R Task 14). `suspender` is a process that only suspends and resumes the engine around its own
/// use of the data home (`withEngineSuspended`, Task 16); it sends no build stamp.
public enum ClientRole: String, Codable, Sendable, CaseIterable {
    case app, cli, suspender
}

/// What `Subscribe` streams: the service's state, its log (owner proof required), or the database's change counters
/// (`changes`, Plan P Task 6: topic ids and counters only, no data; no proof).
public enum EventStream: String, Codable, Sendable, CaseIterable {
    case state, log, changes
}

/// How `Shutdown` stops the engine: within the shutdown bound, or at once.
public enum ShutdownMode: String, Codable, Sendable {
    case graceful, now
}

/// A request on the engine socket. `type` names it on the wire (`Envelope.type`); `Response` is what answers it.
public protocol WireRequest: Codable, Sendable {
    associatedtype Response: Codable & Sendable
    static var type: String { get }
}

/// A request that carries an owner proof (`OwnerProof`); `EngineClient.send(_:ownerKey:)` signs it.
public protocol OwnerRequest: WireRequest {}

/// An empty answer: the request was taken.
public struct Ack: Codable, Equatable, Sendable {
    public init() {}
}

/// The answer to a request the service may defer (`RestartForUpgrade` while suspended).
public struct Accepted: Codable, Equatable, Sendable {
    public var deferredUntilResume: Bool
    public init(deferredUntilResume: Bool) { self.deferredUntilResume = deferredUntilResume }
}

// MARK: Requests

/// The first request on every connection; answered with `Welcome` (even across a build mismatch, so the client learns the
/// engine's stamp).
public struct Hello: WireRequest, Equatable {
    public typealias Response = Welcome
    public static let type = "Hello"
    public var `protocol`: Int
    public var role: ClientRole
    public var build: BuildStamp?
    public var pid: Int32
    public init(protocol: Int = WireProtocol.version, role: ClientRole, build: BuildStamp?, pid: Int32) {
        self.protocol = `protocol`
        self.role = role
        self.build = build
        self.pid = pid
    }
}

public struct Welcome: Codable, Equatable, Sendable {
    public static let type = "Welcome"
    public var `protocol`: Int
    public var build: BuildStamp
    public var schemaVersion: String
    public var engineId: String
    public var state: ServiceState
    /// This connection's owner-proof nonce (`OwnerProof`).
    public var nonce: Data
    /// What this engine serves beyond the protocol version (`WireCapability`); nil from an engine that predates the list
    /// (an older client ignores the key). Plan P Task 6: a client subscribes to `changes` only when it is listed.
    public var capabilities: [String]?
    public init(protocol: Int = WireProtocol.version, build: BuildStamp, schemaVersion: String, engineId: String,
                state: ServiceState, nonce: Data, capabilities: [String]? = nil) {
        self.protocol = `protocol`
        self.build = build
        self.schemaVersion = schemaVersion
        self.engineId = engineId
        self.state = state
        self.nonce = nonce
        self.capabilities = capabilities
    }
}

/// The names a `Welcome` lists in `capabilities`: what an engine serves that an older one, of the same protocol version, does
/// not.
public enum WireCapability {
    /// The `changes` event stream (`EventStream.changes`, Plan P Task 6).
    public static let changes = "changes"
    /// Every capability this build serves.
    public static let all = [changes]
}

extension Welcome {
    /// Whether the engine listed `capability` (an engine that sent no list serves none).
    public func serves(_ capability: String) -> Bool {
        guard let capabilities else { return false }
        return capabilities.contains(capability)
    }
}

public struct StatusRequest: WireRequest, Equatable {
    public typealias Response = EngineStatusReport
    public static let type = "StatusRequest"
    public init() {}
}

/// Opens the event streams on this connection (`ServiceEvent`). A log subscription needs an owner proof
/// (`RequestPolicy`); a state or changes subscription does not. A later `Subscribe` on the same connection replaces the
/// streams it asked for.
public struct Subscribe: WireRequest, Equatable {
    public typealias Response = Ack
    public static let type = "Subscribe"
    public var streams: Set<EventStream>
    public init(streams: Set<EventStream>) { self.streams = streams }
}

/// Asks for a tick soon. Send-only and rate-limited by the service; nothing answers it.
public struct Nudge: WireRequest, Equatable {
    public typealias Response = Ack
    public static let type = "Nudge"
    public init() {}
}

/// Runs the doctor again (and is the only way out of `crashLoop`).
public struct Recheck: OwnerRequest, Equatable {
    public typealias Response = Ack
    public static let type = "Recheck"
    public init() {}
}

public struct LoadSecrets: OwnerRequest, Equatable {
    public typealias Response = Ack
    public static let type = "LoadSecrets"
    public var interactive: Bool
    public init(interactive: Bool) { self.interactive = interactive }
}

/// Holds the engine for `holderPid`'s own use of the data home; suspends stack, one per holder.
public struct Suspend: OwnerRequest, Equatable {
    public typealias Response = Ack
    public static let type = "Suspend"
    public var reason: String
    public var holderPid: Int32
    public init(reason: String, holderPid: Int32) {
        self.reason = reason
        self.holderPid = holderPid
    }
}

/// Ends the sender's own suspend (only the pid that suspended may).
public struct Resume: OwnerRequest, Equatable {
    public typealias Response = Ack
    public static let type = "Resume"
    public init() {}
}

public struct Shutdown: OwnerRequest, Equatable {
    public typealias Response = Ack
    public static let type = "Shutdown"
    public var mode: ShutdownMode
    public init(mode: ShutdownMode) { self.mode = mode }
}

/// Drains the engine and restarts the service on the new build (exit 75).
public struct RestartForUpgrade: OwnerRequest, Equatable {
    public typealias Response = Accepted
    public static let type = "RestartForUpgrade"
    public init() {}
}

/// Ruling R-R2: holds the engine (nothing new starts) while an update waits, for a lease the client renews. `holder` names
/// this hold (a token the client mints per hold, 1 to 64 characters): sent again with the same one it renews that lease, and
/// holds of several holders stand side by side, the engine held until the longest ends.
public struct HoldForUpgrade: OwnerRequest, Equatable {
    public typealias Response = HoldStatus
    public static let type = "HoldForUpgrade"
    public var leaseSeconds: Int
    public var holder: String
    public init(leaseSeconds: Int, holder: String) {
        self.leaseSeconds = leaseSeconds
        self.holder = holder
    }
    /// A token for a new hold.
    public static func newHolder() -> String { UUID().uuidString }
}

/// Ends `holder`'s hold, and only that one.
public struct ReleaseHold: OwnerRequest, Equatable {
    public typealias Response = HoldStatus
    public static let type = "ReleaseHold"
    public var holder: String
    public init(holder: String) { self.holder = holder }
}

public struct HoldStatus: Codable, Equatable, Sendable {
    /// Whether any holder's hold stands, and how long the longest has left.
    public var held: Bool
    public var leaseRemainingSeconds: Int
    public var runningByCompany: [String: Int]
    /// Everything a stop now would cut short: turns, checks, merges, releases, concierge runs, main smokes and model probes
    /// (what `RestartForUpgrade` waits for). Nil from a service that does not say: unknown, never none.
    public var drainable: Int?
    public init(held: Bool, leaseRemainingSeconds: Int, runningByCompany: [String: Int], drainable: Int? = nil) {
        self.held = held
        self.leaseRemainingSeconds = leaseRemainingSeconds
        self.runningByCompany = runningByCompany
        self.drainable = drainable
    }
}

// MARK: Errors and events

/// A refused request, as the response's body (`Envelope.type == WireError.type`).
public enum WireError: Error, Codable, Equatable, Sendable, CustomStringConvertible {
    public static let type = "Error"
    case ownerProofRequired
    case buildMismatch(engine: BuildStamp, client: BuildStamp)
    case protocolMismatch(engine: Int, client: Int)
    case refused(String)

    public var description: String {
        switch self {
        case .ownerProofRequired: "the engine needs the owner's proof for that"
        case .buildMismatch(let engine, let client): "the engine is build \(engine.build), this is build \(client.build)"
        case .protocolMismatch(let engine, let client): "the engine speaks protocol \(engine), this speaks \(client)"
        case .refused(let why): why
        }
    }
}

/// What a subscription streams. `changed` (Plan P Task 6) carries the change counters (`ChangedEvent`); a client of an older
/// build never subscribes to it, and drops an event it cannot read.
public enum ServiceEvent: Codable, Equatable, Sendable {
    public static let type = "Event"
    case state(ServiceState)
    case log(String)
    case changed(ChangedEvent)
}

/// Every request type on the wire (`WireTests.everyRequestHasPolicyRow`).
public enum WireMessages {
    public static let requestTypes: [any WireRequest.Type] = [
        Hello.self, StatusRequest.self, Subscribe.self, Nudge.self, Recheck.self, LoadSecrets.self, Suspend.self, Resume.self,
        Shutdown.self, RestartForUpgrade.self, HoldForUpgrade.self, ReleaseHold.self,
    ]
}
