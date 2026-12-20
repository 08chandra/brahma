import Testing
import Foundation
@testable import BrahmaService
@testable import BrahmaEngineClient
@testable import BrahmaCore
import BrahmaSafety

/// `BRAHMA_LOGIN_SHELL`: whom a test's or a script's service asks. It counts, and is carried into the LaunchAgent and to an
/// unmanaged run, only with a data home that is not the default one: no variable makes the owner's own engine run another
/// program at its start, or keeps it from asking the account's shell.
@Suite(.scratch) struct LoginShellSwitchTests {
    @Test func theSwitchCountsAndIsCarriedOnlyForANonDefaultHome() throws {
        let home = try tempDir()
        let paths = BrahmaPaths(home: home, workspaces: home.appending(path: "ws", directoryHint: .isDirectory))
        let elsewhere = try tempDir()   // the default home is another one: `paths` is a test's
        func asked(_ value: String?, defaultHome: URL) -> LoginPath.Asked {
            var given: [String: String] = [:]
            given["BRAHMA_LOGIN_SHELL"] = value
            return LoginPath.asked(environment: given, paths: paths, defaultHome: defaultHome)
        }
        func carried(_ value: String?, defaultHome: URL) -> String? {
            var given = ["BRAHMA_HOME": home.path]
            given["BRAHMA_LOGIN_SHELL"] = value
            return LaunchAgentPlist.environment(paths: paths, from: given, defaultHome: defaultHome)["BRAHMA_LOGIN_SHELL"]
        }
        // A home that is not the default one.
        #expect(asked(nil, defaultHome: elsewhere) == .account)
        #expect(asked("none", defaultHome: elsewhere) == .nobody)
        #expect(asked("/bin/bash", defaultHome: elsewhere) == .shell("/bin/bash"))
        #expect(asked("bash", defaultHome: elsewhere) == .account, "not a path: as if not set")
        #expect(asked("", defaultHome: elsewhere) == .account)
        #expect(carried("none", defaultHome: elsewhere) == "none" && carried("/bin/bash", defaultHome: elsewhere) == "/bin/bash")
        #expect(carried("bash", defaultHome: elsewhere) == nil && carried(nil, defaultHome: elsewhere) == nil)
        #expect(UnmanagedLauncher.environment(paths: paths, from: ["BRAHMA_LOGIN_SHELL": "none", "PATH": "/x"],
                                              defaultHome: elsewhere)["BRAHMA_LOGIN_SHELL"] == "none")

        // The default home (here `paths`' own, in either spelling): the variable is as if not set, and goes nowhere.
        let spellings = [home, URL(fileURLWithPath: home.path.uppercased(), isDirectory: true)]
        for own in spellings {
            #expect(asked("none", defaultHome: own) == .account)
            #expect(asked("/bin/bash", defaultHome: own) == .account)
            #expect(carried("none", defaultHome: own) == nil && carried("/bin/bash", defaultHome: own) == nil)
            #expect(UnmanagedLauncher.environment(paths: paths, from: ["BRAHMA_LOGIN_SHELL": "/bin/bash", "PATH": "/x"],
                                                  defaultHome: own)["BRAHMA_LOGIN_SHELL"] == nil)
            let plist = try LaunchAgentPlist.render(program: URL(fileURLWithPath: "/opt/brahma/bin/brahma"), paths: paths,
                                                  environment: ["BRAHMA_LOGIN_SHELL": "/bin/bash"], defaultHome: own)
            #expect(!String(decoding: plist, as: UTF8.self).contains("BRAHMA_LOGIN_SHELL"))
        }
        // The real default home, with whatever this process's environment holds.
        let real = BrahmaPaths.from(environment: [:])
        #expect(LoginPath.asked(environment: ["BRAHMA_LOGIN_SHELL": "/bin/bash"], paths: real) == .account)
        #expect(LaunchAgentPlist.environment(paths: real, from: ["BRAHMA_LOGIN_SHELL": "none"])["BRAHMA_LOGIN_SHELL"] == nil)
    }
}
