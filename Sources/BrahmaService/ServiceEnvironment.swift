import Foundation

/// The service process's environment as it was when the process started, read once.
///
/// The start changes the live environment (`LoginPath.apply`: `setenv` of `PATH` and the account's names) while the
/// socket's threads already run: the socket opens first, so that the app sees the engine starting. `setenv` and a read of
/// the live block race, and `ProcessInfo.environment` copies all of it. So everything that runs on a request's thread reads
/// this copy, and only the start itself (`LoginPath.apply`, and the tools it resolves right after) reads the live one.
public enum ServiceEnvironment {
    /// Taken at first use: `EngineService.init` touches it, before any socket is open and before anything is set.
    public static let atStart: [String: String] = ProcessInfo.processInfo.environment
}
