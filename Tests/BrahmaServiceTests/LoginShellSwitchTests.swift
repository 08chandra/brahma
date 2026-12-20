import Testing
import Foundation
@testable import BrahmaService
@testable import BrahmaEngineClient
@testable import BrahmaCore
import BrahmaSafety

/// `BRAHMA_LOGIN_SHELL`: whom the service asks, carried into the LaunchAgent and to an unmanaged run.
@Suite(.scratch) struct LoginShellSwitchTests {
    @Test func theSwitchSaysWhomToAskAndIsCarriedToTheService() throws {
        #expect(LoginPath.asked(environment: [:]) == .account)
        #expect(LoginPath.asked(environment: ["BRAHMA_LOGIN_SHELL": "none"]) == .nobody)
        #expect(LoginPath.asked(environment: ["BRAHMA_LOGIN_SHELL": "/bin/bash"]) == .shell("/bin/bash"))
        #expect(LoginPath.asked(environment: ["BRAHMA_LOGIN_SHELL": "bash"]) == .account, "not a path: as if not set")
        #expect(LoginPath.asked(environment: ["BRAHMA_LOGIN_SHELL": ""]) == .account)
        let home = try tempDir()
        let paths = BrahmaPaths(home: home, workspaces: home.appending(path: "ws", directoryHint: .isDirectory))
        func carried(_ value: String?) -> String? {
            var given = ["BRAHMA_HOME": home.path]
            given["BRAHMA_LOGIN_SHELL"] = value
            return LaunchAgentPlist.environment(paths: paths, from: given)["BRAHMA_LOGIN_SHELL"]
        }
        #expect(carried("none") == "none" && carried("/bin/bash") == "/bin/bash")
        #expect(carried("bash") == nil && carried(nil) == nil)
        #expect(UnmanagedLauncher.environment(paths: paths, from: ["BRAHMA_LOGIN_SHELL": "none", "PATH": "/x"])["BRAHMA_LOGIN_SHELL"] == "none")
    }
}
