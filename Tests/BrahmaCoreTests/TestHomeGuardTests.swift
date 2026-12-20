import Testing
import Foundation
@testable import BrahmaFoundation

/// No test plants anything in the owner's real home. An engine's sandbox canary plants tokens in the user's home, `~/.ssh` and
/// the like, and leaves them there when it is killed, so every `brahma` a test starts has a user home of its own in the
/// test's scratch: `cliEnvironment(home:)` gives it one and `ownHomeProblem` says what is wrong with an environment that has
/// none. The owner's opt-in live runs (`Live*`) are the exception: they check the real home.
@Suite(.scratch) struct TestHomeGuardTests {
    static let launch = #"brahmaExecutableURL\(\)|builtBrahmaBinary\(\)|builtProduct\("brahma"\)"#
    static let home = #"cliEnvironment\(home:|ownHomeProblem\("#
    /// What names the program and starts nothing, by exact text: the definitions, where the build put it, and the canary
    /// process-probe tests, which copy it as their hook into a scratch world with a user home of its own (`CanaryWorld`).
    static let notALaunch = ["func brahmaExecutableURL() -> URL { builtBrahmaBinary() }", "func brahmaExecutableURL() -> URL { builtProduct(\"brahma\") }",
                             "func builtBrahmaBinary() -> URL {\n    builtProduct(\"brahma\")\n}", "brahmaExecutableURL().deletingLastPathComponent()",
                             "hookExecutable: builtProduct(\"brahma\").path", "installed.canary = canary(builtProduct(\"brahma\").path)"]

    /// The functions (at most 4 columns in, so a nested one belongs to the one around it) that start `brahma` with no home.
    static func offenders(_ text: String) -> (launchers: Int, without: [String]) {
        var code = text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
        for exact in notALaunch { code = code.replacingOccurrences(of: exact, with: "") }
        var functions = [""]
        for line in code.components(separatedBy: "\n") {
            if line.range(of: #"^ {0,4}[^ /].*\b(func\s|init[?(<])"#, options: .regularExpression) != nil { functions.append("") }
            functions[functions.count - 1] += line + "\n"
        }
        let launchers = functions.filter { $0.range(of: launch, options: .regularExpression) != nil }
        return (launchers.count, launchers.filter { $0.range(of: home, options: .regularExpression) == nil }.map { String($0.prefix(120)) })
    }

    static func files() throws -> [(name: String, text: String)] {
        let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        var out: [(String, String)] = []
        for case let file as URL in try #require(FileManager.default.enumerator(at: tests, includingPropertiesForKeys: nil))
        where file.pathExtension == "swift" && file.lastPathComponent != "TestHomeGuardTests.swift" {
            out.append((file.deletingLastPathComponent().lastPathComponent + "/" + file.lastPathComponent, try String(contentsOf: file, encoding: .utf8)))
        }
        return out
    }

    @Test func everyStartedBrahmaHasAHomeOfItsOwn() throws {
        var launchers = 0
        for (name, text) in try Self.files() where !name.contains("/Live") && name != "BrahmaCoreTests/NoKeychainTests.swift" {
            let found = Self.offenders(text)
            launchers += found.launchers
            #expect(found.without.isEmpty, "\(name): start brahma with cliEnvironment(home:): \(found.without)")
        }
        #expect(launchers > 40, "\(launchers)")
    }

    /// Only the two `cliEnvironment`s set the variable for a `brahma` (the other files listed check what is done with it); the launchers that take an environment
    /// refuse one without a home.
    @Test func theHomeComesFromOnePlace() throws {
        let files = try Self.files()
        let named = files.filter { $0.text.contains("CFFIXED_USER_HOME") }.map(\.name).sorted()
        #expect(named == ["BrahmaAppModelTests/AppDefaultsTests+Process.swift", "BrahmaCLITests/CLITestSupport.swift",
                          "BrahmaCLITests/EngineServeCommandTests.swift", "BrahmaCoreTests/TestSupport.swift",
                          "BrahmaServiceTests/ServiceInstallerTests+Process.swift"], "\(named)")
        for support in ["BrahmaCLITests/CLITestSupport.swift", "BrahmaCoreTests/TestSupport.swift"] {
            let text = try #require(files.first { $0.name == support }?.text)
            #expect(text.contains("\"CFFIXED_USER_HOME\": user.path]"), "\(support)")
        }
        let needle = "precondition(ownHomeProblem("
        let count = { (name: String) in (files.first { $0.name == name }?.text.components(separatedBy: needle).count ?? 1) - 1 }
        #expect(count("BrahmaCLITests/EngineServeCommandTests.swift") == 2, "runBrahma and ServeProcess")
        #expect(count("BrahmaCLITests/CLIOutputFreezeTests.swift") == 1)
    }

    @Test func theGuardSeesALauncherWithoutAHome() throws {
        let source = """
            func good() { let p = Process(); p.executableURL = brahmaExecutableURL(); p.environment = cliEnvironment(home: home) }
            @Test func bad() throws { p.executableURL = builtProduct("brahma"); p.environment = ["BRAHMA_HOME": home.path] }
            private static func alsoBad() { let url = builtBrahmaBinary() }
            // brahmaExecutableURL() in a comment
        """
        #expect(Self.offenders(source).launchers == 3)
        #expect(Self.offenders(source).without.count == 2)

        let home = try tempDir()
        let env = cliEnvironment(home: home)
        #expect(ownHomeProblem(env) == nil)
        func changed(_ value: String?) -> [String: String] { var e = env; e["CFFIXED_USER_HOME"] = value; return e }
        #expect(ownHomeProblem(changed(nil)) != nil)
        #expect(ownHomeProblem(changed(home.appending(path: "missing").path)) != nil)
        #expect(ownHomeProblem(changed(try tempDir().path)) != nil, "another test's folder")
        let account = try #require(getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) })
        #expect(ownHomeProblem(changed(account)) != nil)
        // Foundation in a process started with it answers the given home.
        #expect(env["CFFIXED_USER_HOME"] == home.appending(path: "user").path)
    }
}
