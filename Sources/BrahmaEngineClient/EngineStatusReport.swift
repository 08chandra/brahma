import Foundation

/// What `StatusRequest` answers (Plan R Task 14). Plain values: the service maps BrahmaCore's reports into them. Every text
/// in it is the service's and is shown through the gated display paths like any text read off the socket.
public struct EngineStatusReport: Codable, Equatable, Sendable {
    public var state: ServiceState
    public var pid: Int32
    public var build: BuildStamp
    public var startedAt: Date
    public var lastTickAt: Date?
    public var runningByCompany: [String: Int]
    /// Everything a stop now would cut short (`HoldStatus.drainable`); nil from a service that does not say: unknown.
    public var drainable: Int?
    public var holds: [HoldLine]
    public var secretsHeldNames: [String]
    /// The phone-alert credentials the engine can't read (nothing is held for them); nil from a service that does not say.
    public var alertCredentialsUnread: [String]?
    public var canary: CanaryLine?
    public var doctor: DoctorLine?
    public var installer: InstallerStatus
    /// Where the engine's `PATH` is from (final review F1); nil from a service that does not say.
    public var toolPath: ToolPathLine?

    public init(state: ServiceState, pid: Int32, build: BuildStamp, startedAt: Date, lastTickAt: Date? = nil,
                runningByCompany: [String: Int] = [:], drainable: Int? = nil, holds: [HoldLine] = [], secretsHeldNames: [String] = [],
                alertCredentialsUnread: [String]? = nil, canary: CanaryLine? = nil, doctor: DoctorLine? = nil, installer: InstallerStatus,
                toolPath: ToolPathLine? = nil) {
        self.state = state
        self.pid = pid
        self.build = build
        self.startedAt = startedAt
        self.lastTickAt = lastTickAt
        self.runningByCompany = runningByCompany
        self.drainable = drainable
        self.holds = holds
        self.secretsHeldNames = secretsHeldNames
        self.alertCredentialsUnread = alertCredentialsUnread
        self.canary = canary
        self.doctor = doctor
        self.installer = installer
        self.toolPath = toolPath
    }
}

/// Where the engine's `PATH` is from: the owner's login shell, the copy an earlier start saved, or only what launchd gave it.
public struct ToolPathLine: Codable, Equatable, Sendable {
    /// `loginShell`, `saved` or `unavailable`.
    public var source: String
    /// One line saying so (and why the login shell gave none).
    public var detail: String
    /// Set when tools may be missing in turns, checks, previews and deploys: what the owner is told, and what to do.
    public var warning: String?

    public init(source: String, detail: String, warning: String? = nil) {
        self.source = source
        self.detail = detail
        self.warning = warning
    }
}

/// One hold on the engine: what holds it and, when known, since when.
public struct HoldLine: Codable, Equatable, Sendable {
    public var kind: String
    public var detail: String
    public var since: Date?

    public init(kind: String, detail: String, since: Date? = nil) {
        self.kind = kind
        self.detail = detail
        self.since = since
    }
}

/// The sandbox canary's last verdict.
public struct CanaryLine: Codable, Equatable, Sendable {
    public var passed: Bool
    public var detail: String
    /// When that run ended, if known.
    public var at: Date?

    public init(passed: Bool, detail: String, at: Date? = nil) {
        self.passed = passed
        self.detail = detail
        self.at = at
    }
}

/// The doctor's last run, counted.
public struct DoctorLine: Codable, Equatable, Sendable {
    public var passed: Int
    public var warned: Int
    public var failed: Int
    public var at: Date?

    public init(passed: Int, warned: Int, failed: Int, at: Date? = nil) {
        self.passed = passed
        self.warned = warned
        self.failed = failed
        self.at = at
    }
}
