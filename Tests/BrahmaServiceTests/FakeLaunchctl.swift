import Foundation
@testable import BrahmaService

/// Plan R Task 17: the `Launchctl` every installer test uses. It records each call and keeps the "loaded" jobs in memory;
/// it never runs `launchctl` (`ServiceGuardTests.testsNeverReachLaunchd` pins that no test builds a `SystemLaunchctl`).
/// `disabled`: the owner switched the job off in Login Items, so a bootstrap fails as launchd's does.
final class FakeLaunchctl: Launchctl, @unchecked Sendable {
    enum Call: Equatable, Sendable {
        case bootstrap(String), bootout(String), kickstart(String, kill: Bool), kill(String, signal: Int32)
    }

    private let lock = NSLock()
    private var recorded: [Call] = []
    private var loaded: Set<String> = []
    private var isOff: Bool
    private var paths: [URL] = []
    /// SVC-7 review fix 2: the next bootouts answer launchd's "36: Operation now in progress" (the job is unloaded anyway).
    var bootoutsInProgress = 0
    /// The next bootouts are refused: the job stays loaded.
    var bootoutRefusals = 0
    /// The next bootstraps fail (not as a disabled job: launchd refused the plist).
    var bootstrapFailures = 0

    init(disabled: Bool = false) { isOff = disabled }

    /// The full path of every bootstrapped plist, in order.
    var bootstrapped: [URL] { lock.withLock { paths } }

    /// The calls that would change launchd (the read-only `isLoaded`/`isDisabled` are not recorded).
    var calls: [Call] { lock.withLock { recorded } }
    var disabled: Bool {
        get { lock.withLock { isOff } }
        set { lock.withLock { isOff = newValue } }
    }

    func bootstrap(plist: URL) throws {
        try lock.withLock {
            recorded.append(.bootstrap(plist.lastPathComponent))
            paths.append(plist)
            if bootstrapFailures > 0 {
                bootstrapFailures -= 1
                throw LaunchctlError(command: "bootstrap", status: 5, detail: "Bootstrap failed: 5: Input/output error")
            }
            if isOff { throw LaunchctlError(command: "bootstrap", status: 5, detail: "Bootstrap failed: 5: Input/output error") }
            loaded.insert(plist.deletingPathExtension().lastPathComponent)
        }
    }

    func bootout(label: String) throws {
        try lock.withLock {
            recorded.append(.bootout(label))
            if bootoutRefusals > 0 {
                bootoutRefusals -= 1
                throw LaunchctlError(command: "bootout", status: 5, detail: "Boot-out failed: 5: Input/output error")
            }
            if bootoutsInProgress > 0 {
                bootoutsInProgress -= 1
                loaded.remove(label)
                throw LaunchctlError(command: "bootout", status: 36, detail: "Boot-out failed: 36: Operation now in progress")
            }
            guard loaded.remove(label) != nil else { throw LaunchctlError(command: "bootout", status: 3, detail: "No such process") }
        }
    }

    func kickstart(label: String, kill: Bool) throws {
        try lock.withLock {
            recorded.append(.kickstart(label, kill: kill))
            guard loaded.contains(label) else { throw LaunchctlError(command: "kickstart", status: 113, detail: "Could not find service") }
        }
    }

    func isLoaded(label: String) -> Bool { lock.withLock { loaded.contains(label) } }

    func kill(label: String, signal: Int32) throws {
        lock.withLock { recorded.append(.kill(label, signal: signal)) }
    }

    func isDisabled(label: String, plist: URL) -> Bool { lock.withLock { isOff } }
}
