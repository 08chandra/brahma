import Testing
import Foundation
#if canImport(Darwin)
import Darwin
#endif
@testable import BrahmaCore
@testable import BrahmaFoundation
@testable import BrahmaSafety

#if os(macOS)
/// The engine runs its tools outside every sandbox, so none of them may lie where an agent writes: not in a workspace or the
/// data home (`ToolPathsTests`), and not in the two places outside them that turns write, the owner's temp folder and the
/// agents' temp root.
@Suite(.scratch) struct EngineToolRootsTests {
    @Test func noToolFromAPlaceTurnsWrite() throws {
        let inTemp = try tempDir().resolvedForSandbox, outside = try Scratch.homeDir().resolvedForSandbox
        let temp = try #require(SandboxBaseline.darwinDirectory(_CS_DARWIN_USER_TEMP_DIR))
        try #require(SandboxPath.isInside(inTemp.path, temp.path), "the scratch folder of the tests lies in the user temp folder")
        let paths = BrahmaPaths(home: outside.appending(path: "data"), workspaces: outside.appending(path: "wss"))
        let workspace = paths.workspaces.appending(path: "acme").path
        for root in [inTemp, outside] { try FakeTools.install(at: root.appending(path: "bin/git"), "echo 'git version 2.50.1'") }
        let planted = inTemp.appending(path: "bin").path, good = outside.appending(path: "bin").path
        // A link in the temp folder is judged by where it leads (version managers keep such links there).
        let link = inTemp.appending(path: "link").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: good)
        try ToolPaths.withIsolatedSlot { () throws in
            #expect(ToolPaths.installForEngine(paths: paths, workspacePaths: [], path: planted) == .failure(.gitMissing))
            #expect(try ToolPaths.installForEngine(paths: paths, workspacePaths: [], path: "\(planted):\(good)").get().git == good + "/git")
            #expect(try ToolPaths.installForEngine(paths: paths, workspacePaths: [], path: link).get().git == link + "/git")
            #expect(ToolPaths.installForMCPServer(git: planted + "/git", paths: paths, databaseHome: paths.home, companyWorkspace: workspace)
                    == .failure(.gitMissing))
            #expect(try ToolPaths.installForMCPServer(git: good + "/git", paths: paths, databaseHome: paths.home, companyWorkspace: workspace).get().git
                    == good + "/git")
        }
        #expect(BrahmaPaths.placesTurnsWrite.map(\.path) == [temp.path, SandboxBaseline.defaultClaudeTmpRoot.path])
    }
}
#endif
