import Foundation
#if canImport(Darwin)
import Darwin
#endif
#if canImport(ServiceManagement)
import ServiceManagement
#endif
import BrahmaCore

/// A `launchctl` call that did not succeed: the subcommand, its exit status and what it said (engine-composed: `launchctl`'s
/// own words, flattened by the caller before they reach a terminal).
public struct LaunchctlError: Error, Equatable, Sendable, CustomStringConvertible {
    public let command: String
    public let status: Int32
    public let detail: String

    public init(command: String, status: Int32, detail: String) {
        self.command = command
        self.status = status
        self.detail = detail
    }

    public var description: String {
        "launchctl \(command) failed (status \(status))" + (detail.isEmpty ? "" : ": \(detail)")
    }
}

/// The launchd calls the installer makes (Plan R Task 17, spec §6.4.2). `SystemLaunchctl` runs the fixed `/bin/launchctl`;
/// tests hand `ServiceInstaller` a fake, so no test ever reaches launchd (`ServiceGuardTests.launchctlOnlyInInstall`).
public protocol Launchctl: Sendable {
    /// Loads the job the plist at `plist` describes into the owner's GUI domain.
    func bootstrap(plist: URL) throws
    /// Unloads the job (launchd stops it as it would at logout: SIGTERM, then SIGKILL after the plist's `ExitTimeOut`).
    func bootout(label: String) throws
    /// Starts the job now; `kill`: kill a running instance first (`kickstart -k`).
    func kickstart(label: String, kill: Bool) throws
    /// Whether the job is loaded in the owner's GUI domain.
    func isLoaded(label: String) -> Bool
    /// Sends `signal` to the job's process through launchd.
    func kill(label: String, signal: Int32) throws
    /// Whether the owner turned the job off: System Settings › Login Items (Background Items), or `launchctl disable`. A
    /// bootstrap of a disabled job fails; the caller then runs the service unmanaged.
    func isDisabled(label: String, plist: URL) -> Bool
}

/// No launchd at all: what a shell under the unmanaged switch gets (`UnmanagedLauncher.noLaunchd`). Nothing is loaded or
/// disabled, and every call that would change launchd throws.
public struct NoLaunchctl: Launchctl {
    public init() {}

    static func refused(_ command: String) -> LaunchctlError {
        LaunchctlError(command: command, status: -1, detail: "launchd is not used under \(UnmanagedLauncher.environmentSwitch)=1")
    }

    public func bootstrap(plist: URL) throws { throw Self.refused("bootstrap") }
    public func bootout(label: String) throws { throw Self.refused("bootout") }
    public func kickstart(label: String, kill: Bool) throws { throw Self.refused("kickstart") }
    public func isLoaded(label: String) -> Bool { false }
    public func kill(label: String, signal: Int32) throws { throw Self.refused("kill") }
    public func isDisabled(label: String, plist: URL) -> Bool { false }
}

/// The real `launchctl` (`ToolPaths.fixedLaunchctl`), started through the kernel's `Spawn` with a fixed argv and a fixed,
/// minimal environment; every call is bounded.
public struct SystemLaunchctl: Launchctl {
    public let uid: uid_t
    static let timeout: Duration = .seconds(30)

    public init(uid: uid_t = getuid()) { self.uid = uid }

    var domain: String { "gui/\(uid)" }
    func target(_ label: String) -> String { "\(domain)/\(label)" }

    func run(_ arguments: [String]) throws -> Spawn.Output {
        if let why = Self.testRefusal() { throw LaunchctlError(command: arguments.first ?? "", status: -1, detail: why) }
        return try Spawn.run(ToolPaths.fixedLaunchctl, arguments, cwd: URL(fileURLWithPath: "/", isDirectory: true),
                      env: ["PATH": UnmanagedLauncher.launchdPath], timeout: Self.timeout, outputCap: 256 * 1024)
    }

    func checked(_ arguments: [String]) throws {
        let out = try run(arguments)
        guard out.status == 0 else {
            let said = String(decoding: out.stderr.isEmpty ? out.stdout : out.stderr, as: UTF8.self)
            throw LaunchctlError(command: arguments.first ?? "", status: out.status,
                                 detail: said.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    public func bootstrap(plist: URL) throws { try checked(["bootstrap", domain, plist.path]) }
    public func bootout(label: String) throws { try checked(["bootout", target(label)]) }
    public func kickstart(label: String, kill: Bool) throws { try checked(["kickstart"] + (kill ? ["-k"] : []) + [target(label)]) }
    public func kill(label: String, signal: Int32) throws { try checked(["kill", String(signal), target(label)]) }

    public func isLoaded(label: String) -> Bool {
        do { return try run(["print", target(label)]).status == 0 } catch { return false }
    }

    public func isDisabled(label: String, plist: URL) -> Bool {
        if Self.testRefusal() != nil { return false }
        #if canImport(ServiceManagement)
        // macOS 13+: a job the owner switched off in Login Items needs their approval again.
        if SMAppService.statusForLegacyPlist(at: plist) == .requiresApproval { return true }
        #endif
        let out: Spawn.Output
        do { out = try run(["print-disabled", domain]) } catch { return false }
        guard out.status == 0 else { return false }
        return Self.disabled(label: label, in: String(decoding: out.stdout, as: UTF8.self))
    }

    /// The runtime backstop behind `ServiceGuardTests` (SVC-7 review fix 5): why launchd may not be reached from this process,
    /// or nil. A test process (the XCTest or swift-testing runner, by its name or XCTest's variables), anything run under
    /// `scripts/test.sh` (`BRAHMA_TEST_TIER`), and any process whose data home is a test scratch root (`brahma-test-<pid>` in
    /// `$TMPDIR`, `.brahma-test-<pid>` in the home: every `brahma` a test starts) never runs `launchctl`.
    public static func testRefusal(environment: [String: String] = ProcessInfo.processInfo.environment,
                                   processName: String = ProcessInfo.processInfo.processName) -> String? {
        let refusal = "launchctl is never run by a test or a process a test started"
        if ["xctest", "swiftpm-testing-helper"].contains(processName.lowercased()) { return refusal }
        for key in ["XCTestConfigurationFilePath", "XCTestBundlePath", "XCTestSessionIdentifier", "BRAHMA_TEST_TIER"]
        where environment[key] != nil {
            return refusal
        }
        if let home = environment["BRAHMA_HOME"] {
            for part in URL(fileURLWithPath: home).pathComponents where part.hasPrefix("brahma-test-") || part.hasPrefix(".brahma-test-") {
                return refusal
            }
        }
        return nil
    }

    /// Whether `print-disabled` output lists `label` as disabled (`"label" => disabled`, or `=> true` on older systems).
    static func disabled(label: String, in output: String) -> Bool {
        let quoted = "\"\(label)\""
        for line in output.split(separator: "\n") {
            let parts = line.components(separatedBy: "=>")
            guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == quoted else { continue }
            let verdict = parts[1].trimmingCharacters(in: .whitespaces)
            return verdict == "disabled" || verdict == "true"
        }
        return false
    }
}
