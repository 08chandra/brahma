import Foundation
import BrahmaCore

/// The app's way to the bundled `brahma`, the program the engine runs: one bounded run of it, started only from where the
/// installer lets the engine run (`LaunchAgentPlist.placeRefusal`) and with the engine's small fixed environment
/// (`UnmanagedLauncher.environment`).
package struct OwnerHelper: Sendable {
    /// One run, all of it: what the tests look at. `input` is the only place a value is ever in.
    package struct Launch: Sendable {
        package var program: String
        package var arguments: [String]
        package var environment: [String: String]
        package var input: Data
        package var timeout: TimeInterval
    }

    /// How a run ended: nil when it succeeded, else why not, in the helper's words.
    package typealias Runner = @Sendable (Launch) -> String?

    /// Long enough for the several tries of an add, and for the owner to unlock a locked Keychain.
    package static let timeout: TimeInterval = 30
    static let alertTimeout: TimeInterval = 60

    private let program: URL?
    private let paths: BrahmaPaths
    private let environment: [String: String]
    private let runner: Runner

    package init(program: URL?, paths: BrahmaPaths, environment: [String: String] = ProcessInfo.processInfo.environment,
                 runner: @escaping Runner = OwnerHelper.run) {
        self.program = program
        self.paths = paths
        self.environment = environment
        self.runner = runner
    }

    /// Nil when it succeeded, else why not. Blocking.
    package func launch(_ arguments: [String], input: Data = Data(), timeout: TimeInterval = OwnerHelper.timeout) -> String? {
        guard let program else { return "this app has no engine program (Contents/Helpers/brahma is missing)" }
        if let why = LaunchAgentPlist.programRefusal(program) ?? LaunchAgentPlist.placeRefusal(program, paths: paths) { return why }
        return runner(Launch(program: program.path, arguments: arguments,
                             environment: UnmanagedLauncher.environment(paths: paths, from: environment), input: input, timeout: timeout))
    }

    /// The run itself (`GroupExec`): the input through a pipe that is closed behind it, the output only for the reason of a
    /// failure.
    package static func run(_ launch: Launch) -> String? {
        var ends: [Int32] = [-1, -1]
        guard pipe(&ends) == 0 else { return "no pipe (\(String(cString: strerror(errno))))" }
        let (readEnd, writeEnd) = (ends[0], ends[1])
        for end in ends { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
        // A helper that ends without reading must not take the app down with SIGPIPE.
        _ = fcntl(writeEnd, F_SETNOSIGPIPE, 1)
        let input = launch.input, written = DispatchSemaphore(value: 0)
        // On a thread of its own: a pipe holds less than the largest value, and the run has the time limit.
        let writer = Thread {
            input.withUnsafeBytes { bytes in
                var rest = bytes[...]
                while !rest.isEmpty {
                    let n = write(writeEnd, UnsafeRawBufferPointer(rebasing: rest).baseAddress, rest.count)
                    if n < 0, errno == EINTR { continue }
                    guard n > 0 else { break }
                    rest = rest.dropFirst(n)
                }
            }
            close(writeEnd)
            written.signal()
        }
        writer.name = "brahma helper input"
        writer.start()
        let result = GroupExec.run(executable: launch.program, arguments: launch.arguments, environment: launch.environment,
                                   stdin: readEnd, output: .capture(cap: 4096, stderr: true), timeout: launch.timeout)
        close(readEnd)   // the last reader: a writer still waiting ends here
        written.wait()
        if let error = result.error { return error }
        if result.timedOut { return "brahma did not finish within \(Int(launch.timeout)) seconds" }
        guard result.status != 0 else { return nil }
        // `fail`'s line is the last one.
        let line = String(decoding: result.output, as: UTF8.self).split(separator: "\n").last.map(String.init) ?? ""
        let said = PathBytes.dropping(line, prefix: "brahma: ") ?? line
        return said.isEmpty ? "brahma ended with status \(result.status)" : TerminalText.sanitize(said)
    }
}

/// The app's vault over the Keychain: `brahma` stores and removes (`SecretHandoff`), so the engine reads what the owner saves in
/// the app without a question; the app's own reads go to the Keychain as before.
package struct HelperSecretVault: DelegatedSecretVault {
    private let reading: any SecretVault
    private let helper: OwnerHelper

    package init(reading: any SecretVault, helper: OwnerHelper) {
        self.reading = reading
        self.helper = helper
    }

    package func set(companyId: String, name: String, value: String) throws {
        try send(SecretHandoff(.set, scope: companyId, name: name, value: value))
    }

    package func value(companyId: String, name: String) throws -> String? { try reading.value(companyId: companyId, name: name) }

    package func delete(companyId: String, name: String) throws {
        try send(SecretHandoff(.delete, scope: companyId, name: name))
    }

    package func nonInteractive() -> any SecretVault { HelperSecretVault(reading: reading.nonInteractive(), helper: helper) }

    package func sendTestAlert() throws {
        if let why = helper.launch(["push", "test"], timeout: OwnerHelper.alertTimeout) { throw WorkError.invalid(why) }
    }

    private func send(_ request: SecretHandoff) throws {
        guard let why = helper.launch(SecretHandoff.arguments, input: try request.encoded()) else { return }
        // The helper's own vault error says so already.
        throw SecretError.vaultFailed(PathBytes.dropping(why, prefix: SecretError.vaultFailed("").message).map { String($0) } ?? why)
    }
}
