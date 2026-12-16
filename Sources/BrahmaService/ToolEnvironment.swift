import Foundation
import BrahmaCore

/// The engine tools a host hands the orchestrator (Plan R Task 15: moved here from `EngineHost.swift`, unchanged).
public struct EngineTools: Equatable, Sendable {
    public var claudePath: String // not drawn: the engine tool the host launches
    public var mcpExecutable: String // not drawn: the engine tool the host launches

    public init(claudePath: String, mcpExecutable: String) {
        self.claudePath = claudePath
        self.mcpExecutable = mcpExecutable
    }
}

/// Why the engine's tools could not be set up (Plan R Task 15: moved here from `EngineHost.swift`).
public enum EngineSetupError: Error, Equatable {
    case claudeNotFound
    /// `BRAHMA_CLAUDE` holds a path that is not absolute (B9: never looked up on PATH or in a working directory).
    case claudeOverrideNotAbsolute(String)
    case helperMissing(path: String)
    /// The service's resolution (spike 2, ruling 23): neither the pinned `BRAHMA_CLAUDE` (nil when none is set) nor the
    /// service's `PATH` gives an executable `claude`. A doctor failure, never a crash loop.
    case claudeNotResolved(pinned: String?, path: String)

    package var message: String {
        switch self {
        case .claudeNotFound:
            "Can't find the claude CLI. Install Claude Code, or set BRAHMA_CLAUDE to its path, then relaunch Brahma."
        case .claudeOverrideNotAbsolute(let value):
            "BRAHMA_CLAUDE must be an absolute path to the claude CLI; '\(String(value.prefix(300)))' is not. Fix it, then relaunch Brahma."
        case .helperMissing(let path):
            "Brahma's helper tool is missing at \(path). Rebuild the app with scripts/make-app.sh."
        case .claudeNotResolved(let pinned, let path):
            (pinned.map { "BRAHMA_CLAUDE (\(String($0.prefix(300)))) is not an executable file, and " } ?? "BRAHMA_CLAUDE is not set, and ")
                + "no claude CLI is in the engine's PATH (\(String(path.prefix(600)))). Install Claude Code, or set BRAHMA_CLAUDE "
                + "to its absolute path, then start the engine again."
        }
    }
}

/// Where the engine's tools are and what `PATH` it runs with (Plan R Task 15, ruling 15): the pure parts of the app's
/// `ToolLocator` (`claude`, `mcpHelper`, `parseMarkedPath`, `mergePath`), the app's `EngineSetup.resolveTools`, and the
/// service's own resolution (`serviceTools`). Nothing here looks at the file system itself: the app passes its
/// executability check, and the service resolves through `ToolPaths`, which checks owner, mode and executability.
public enum ToolEnvironment {
    public static func mcpHelper(appBundle: URL, executable: URL, isExecutable: (String) -> Bool) -> String? {
        let bundled = appBundle.appending(path: "Contents/Helpers/brahma").path
        if isExecutable(bundled) { return bundled }
        let sibling = executable.deletingLastPathComponent().appending(path: "brahma").path
        return isExecutable(sibling) ? sibling : nil
    }

    /// The `claude` the app's embedded engine is given (B9). `BRAHMA_CLAUDE` is the owner's override: it must be an absolute
    /// path (a relative one is refused) to an executable, and a bad one never falls back. Without it, the bare name `claude`,
    /// which `ClaudeProcessRunner` resolves through `ToolPaths` (the safe absolute PATH directories) at each start;
    /// `engineTool` (that same lookup) only says whether there is one now; before the app installed its tools
    /// (`installEngineTools`) there is none (Ruling S-c1). No PATH walk of its own.
    public static func claude(environment: [String: String],
                              engineTool: (String) throws -> String? = { try ToolPaths.engineTool(named: $0) },
                              isExecutable: (String) -> Bool)
        -> Result<String, EngineSetupError> {
        if let override = environment["BRAHMA_CLAUDE"], !override.isEmpty {
            guard PathBytes.isAbsolute(override) else { return .failure(.claudeOverrideNotAbsolute(override)) }
            return isExecutable(override) ? .success(override) : .failure(.claudeNotFound)
        }
        let found: String?
        do { found = try engineTool("claude") } catch { found = nil }
        return found == nil ? .failure(.claudeNotFound) : .success("claude")
    }

    /// The app's tools for its embedded engine (was `EngineSetup.resolveTools` in `AppDelegate.swift`): the bare name
    /// `claude` (resolved through ToolPaths at each start) or the owner's absolute `BRAHMA_CLAUDE`, and the bundled helper.
    public static func resolveTools(environment: [String: String], appBundle: URL, executable: URL,
                                    isExecutable: (String) -> Bool) -> Result<EngineTools, EngineSetupError> {
        let claude: String
        switch Self.claude(environment: environment, isExecutable: isExecutable) {
        case .success(let found): claude = found
        case .failure(let problem): return .failure(problem)
        }
        guard let helper = mcpHelper(appBundle: appBundle, executable: executable, isExecutable: isExecutable) else {
            return .failure(.helperMissing(path: appBundle.appending(path: "Contents/Helpers/brahma").path))
        }
        return .success(EngineTools(claudePath: claude, mcpExecutable: helper))
    }

    /// The service's tools, resolved to absolute paths at each start (spike 2, ruling 23); the LaunchAgent never relies on a
    /// bare name. Precedence: the pinned `BRAHMA_CLAUDE` (the path the installer wrote into the plist) when it is an absolute
    /// path to an executable `ToolPaths` accepts; else `claude` looked up in `environment`'s `PATH` under the same rules;
    /// else `claudeNotResolved` naming both. The MCP executable is the service's own binary (`brahma`). `forbiddenRoots`:
    /// the data home and the workspaces root, which never hold a tool the engine runs.
    public static func serviceTools(environment: [String: String], selfExecutable: String,
                                    forbiddenRoots: [URL]) -> Result<EngineTools, EngineSetupError> {
        let pinned = environment["BRAHMA_CLAUDE"].flatMap { $0.isEmpty ? nil : $0 }
        if let pinned, PathBytes.isAbsolute(pinned) {
            let url = URL(fileURLWithPath: pinned)
            if let found = ToolPaths.lookup(url.lastPathComponent, path: url.deletingLastPathComponent().path, forbiddenRoots: forbiddenRoots) {
                return .success(EngineTools(claudePath: found, mcpExecutable: selfExecutable))
            }
        }
        let path = environment["PATH"] ?? ""
        if let found = ToolPaths.lookup("claude", path: path, forbiddenRoots: forbiddenRoots) {
            return .success(EngineTools(claudePath: found, mcpExecutable: selfExecutable))
        }
        return .failure(.claudeNotResolved(pinned: pinned, path: path))
    }

    public static func parseMarkedPath(_ output: String) -> String? {
        guard let start = output.range(of: "__BRAHMA_PATH__"),
              let end = output.range(of: "__END__", range: start.upperBound..<output.endIndex) else { return nil }
        let path = String(output[start.upperBound..<end.lowerBound])
        return path.isEmpty ? nil : path
    }

    /// Login entries first, then the current ones, de-duplicated, empty entries dropped.
    public static func mergePath(login: String?, current: String) -> String {
        var seen = Set<String>()
        var merged: [String] = []
        for entry in ((login ?? "") + ":" + current).split(separator: ":", omittingEmptySubsequences: true) {
            if seen.insert(String(entry)).inserted { merged.append(String(entry)) }
        }
        return merged.joined(separator: ":")
    }
}
