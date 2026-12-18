import Testing
import Foundation
@testable import BrahmaService
import BrahmaCore
import BrahmaEngineClient
import BrahmaFoundation
import BrahmaSafety

/// The service's tools (Plan R Task 15, spike 2, ruling 23): `claude` resolved to an absolute path at each start through
/// `ToolPaths`, the pinned `BRAHMA_CLAUDE` first, and no `claude` a doctor failure (the service stays up in `failed`), never
/// a crash loop.
@Suite(.scratch, .timeLimit(.minutes(1)))
struct ToolEnvironmentTests {
    static let me = "/opt/brahma/bin/brahma"

    /// A directory (0755) holding an executable `claude` (0755).
    static func toolDir(_ parent: URL, _ name: String, mode: Int = 0o755) throws -> URL {
        let dir = parent.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let exe = dir.appending(path: "claude")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: exe)
        try FakeTools.fixtureMode(0o755, at: exe)
        if mode != 0o755 { chmod(dir.path, mode_t(mode)) }  // exec-bit fixture: the directory mode is under test
        return dir
    }

    @Test func claudeResolvedToAbsolutePath() throws {
        let scratch = try tempDir()
        let bin = try Self.toolDir(scratch, "bin")
        let empty = scratch.appending(path: "empty", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        let tools = try ToolEnvironment.serviceTools(environment: ["PATH": "relative/bin:\(empty.path):\(bin.path)"],
                                                     selfExecutable: Self.me, forbiddenRoots: []).get()
        #expect(tools.claudePath == bin.appending(path: "claude").path)
        #expect(PathBytes.isAbsolute(tools.claudePath), "never a bare name")
        #expect(tools.mcpExecutable == Self.me, "the service's own binary is the MCP executable")
    }

    /// No `claude` anywhere: a doctor failure naming where it looked (the service then stays up in `failed`:
    /// `ServiceLifecycleTests.missingClaudeStaysUpFailed`).
    @Test func missingClaudeIsDoctorFailure() throws {
        let scratch = try tempDir()
        let empty = scratch.appending(path: "empty", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        let environment = ["PATH": empty.path, "BRAHMA_CLAUDE": empty.appending(path: "claude").path]
        let result = ToolEnvironment.serviceTools(environment: environment, selfExecutable: Self.me, forbiddenRoots: [])
        #expect(result == .failure(.claudeNotResolved(pinned: empty.appending(path: "claude").path, path: empty.path)))
        if case .failure(let problem) = result {
            #expect(problem.message.contains(empty.path), "names where it looked: \(problem.message)")
        }
    }

    /// Each start resolves again: a pinned `claude` that went missing falls back to `PATH`, and comes back when it returns.
    @Test func pinnedClaudeReResolvedWhenMissing() throws {
        let scratch = try tempDir()
        let pinnedDir = try Self.toolDir(scratch, "pinned"), pathDir = try Self.toolDir(scratch, "path")
        let pinned = pinnedDir.appending(path: "claude")
        let environment = ["PATH": pathDir.path, "BRAHMA_CLAUDE": pinned.path]
        func resolve() throws -> String {
            try ToolEnvironment.serviceTools(environment: environment, selfExecutable: Self.me, forbiddenRoots: []).get().claudePath
        }
        #expect(try resolve() == pinned.path)
        let kept = scratch.appending(path: "kept-claude")
        try FileManager.default.moveItem(at: pinned, to: kept)
        #expect(try resolve() == pathDir.appending(path: "claude").path)
        try FileManager.default.moveItem(at: kept, to: pinned)
        #expect(try resolve() == pinned.path)
    }

    /// `BRAHMA_CLAUDE` wins over `PATH` only when it is an absolute path `ToolPaths` accepts: not a relative one, not one
    /// in a world-writable directory, not one inside the data home or the workspaces root.
    @Test func brahmaClaudePrecedence() throws {
        let scratch = try tempDir()
        let pinnedDir = try Self.toolDir(scratch, "pinned"), pathDir = try Self.toolDir(scratch, "path")
        let open = try Self.toolDir(scratch, "open", mode: 0o777)
        let home = try Self.toolDir(scratch, "home")
        let fromPath = pathDir.appending(path: "claude").path
        func resolve(_ pinned: String) throws -> String {
            try ToolEnvironment.serviceTools(environment: ["PATH": pathDir.path, "BRAHMA_CLAUDE": pinned], selfExecutable: Self.me,
                                             forbiddenRoots: [home]).get().claudePath
        }
        #expect(try resolve(pinnedDir.appending(path: "claude").path) == pinnedDir.appending(path: "claude").path)
        #expect(try resolve("") == fromPath)
        #expect(try resolve("pinned/claude") == fromPath, "a relative pin is not used")
        #expect(try resolve(open.appending(path: "claude").path) == fromPath, "a world-writable directory is not used")
        #expect(try resolve(home.appending(path: "claude").path) == fromPath, "nothing inside the data home runs")
        chmod(open.path, 0o755)  // exec-bit fixture: restore the directory mode for cleanup
    }
}
