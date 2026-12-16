import Foundation
import BrahmaCore
import BrahmaService

/// The app's side of the engine's tools: installing them for this process, and the login-shell PATH that a Finder launch
/// lacks. Plan R Task 15: the pure parts (`claude`, `mcpHelper`, `parseMarkedPath`, `mergePath`) moved to BrahmaService's
/// `ToolEnvironment`.
public enum ToolLocator {
    /// Installs the engine's tools for this app process (B9, Ruling S-c1): resolved from `path` (this process's `PATH`) with
    /// the data home, the workspaces directory and every company's workspace as forbidden roots. The app calls it at launch
    /// (before any app-side git), again once the login shell's `PATH` is set (that one replaces the first), and before an
    /// engine restart, each time before `EngineSetup.resolveTools()`. A store that cannot list its companies installs nothing
    /// (every tool then refuses with `notInstalled`, never a lookup without the workspaces).
    @discardableResult
    public static func installEngineTools(paths: BrahmaPaths, store: Store,
                                          path: String = ProcessInfo.processInfo.environment["PATH"] ?? "") -> Result<ToolPaths, ToolPathsError> {
        let workspaces: [String]
        do { workspaces = try store.companies().map(\.workspacePath) } catch { return .failure(.notInstalled) }
        return ToolPaths.installForEngine(paths: paths, workspacePaths: workspaces, path: path)
    }

    /// Asks the user's login shell for its PATH. Output goes to a temp file, not a pipe: a grandchild (such as
    /// `sleep`) would keep a pipe open and block an EOF read past the timeout.
    public static func loginShellPath(shell: String, timeout: Duration = .seconds(3)) -> String? {
        let out = FileManager.default.temporaryDirectory.appending(path: "brahma-path-\(UUID().uuidString).txt")
        guard FileManager.default.createFile(atPath: out.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: out) else { return nil }
        defer {
            try? handle.close()
            try? FileManager.default.removeItem(at: out)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-ilc", "printf '__BRAHMA_PATH__%s__END__' \"$PATH\""]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardOutput = handle
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch { return nil }
        let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
        if done.wait(timeout: .now() + seconds) == .timedOut {
            kill(process.processIdentifier, SIGKILL)
            return nil
        }
        guard let data = try? Data(contentsOf: out) else { return nil }
        return ToolEnvironment.parseMarkedPath(String(decoding: data, as: UTF8.self))
    }
}
