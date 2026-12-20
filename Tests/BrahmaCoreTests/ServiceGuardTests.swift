import Testing
import Foundation
import BrahmaTestSupport
import BrahmaService

/// Plan R Task 17 (Global Constraints; ruling 9): launchd is reached only from `Sources/BrahmaService/Install/` (the
/// installer, its `Launchctl` and the unmanaged launcher), and no test ever reaches it: tests hand the installer a fake
/// `Launchctl` and a scratch `LaunchAgents` directory, and every `brahma` a test starts runs under the unmanaged switch.
@Suite(.scratch) struct ServiceGuardTests {
    static let root = PackageManifest.packageRoot
    static let installDir = "Sources/BrahmaService/Install/"

    /// Outside `Install/`, the files that may mention launchd (`GuardAllowlistTests` pins the count), each with its reason.
    static let launchdMentions: [String: String] = Dictionary(uniqueKeysWithValues: zip(MovedPaths.current([
        "Sources/BrahmaCore/Safety/CanaryProbeSet.swift",
        "Sources/BrahmaSafety/Process/ToolPaths.swift",
        "Sources/BrahmaSafety/Sandbox/SeatbeltProfile.swift",
        "Sources/BrahmaCore/Safety/CanaryProbes.swift",
        "Sources/BrahmaCore/Safety/BuiltinCanaryProbes.swift",
        "Sources/BrahmaCore/Safety/GeneratedCanaryProbes.swift",
        "Sources/BrahmaCore/Runtime/Claude/ClaudeSettings.swift",
    ]), [
        "the canary's cleanup runs `launchctl list`/`remove` for its own `dev.brahma.canary.*` jobs (S7b)",
        "defines `fixedLaunchctl`, the one path launchctl is run by",
        "denies `/bin/launchctl` to sandboxed turns (a mention, not an invocation)",
        "the probe file template's comment text names launchctl (a string, not an invocation)",
        "the canary's built-in `launchctl submit` probe, run only inside the sandbox it must be denied by",
        "the generated probes' `launchctl submit` line, likewise denied",
        "the sandboxed turn's `Bash(launchctl *)` deny rule",
    ]))

    /// A launchd mention: the tool by any spelling, the Login Items API, the GUI domain.
    static let mention = #"(?i)launchctl|\bSMAppService\b|\bServiceManagement\b|bootstrap\s+gui/|"gui/"#
    /// An invocation: running the fixed tool (`Spawn`/`Process` of `ToolPaths.fixedLaunchctl`) or the real `Launchctl`.
    static let invocation = #"\bfixedLaunchctl\b|\bSystemLaunchctl\s*\(|\bSMAppService\b"#

    /// The code of a Swift file, comments removed (a doc comment may name launchctl).
    static func code(_ text: String) -> String {
        text.replacing(/\/\*[\s\S]*?\*\//, with: "").replacing(/\/\/[^\n]*/, with: "")
    }

    static func swiftFiles(under dir: String) throws -> [(path: String, text: String)] {
        let base = root.appending(path: dir)
        var out: [(String, String)] = []
        for case let url as URL in try #require(FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil))
        where url.pathExtension == "swift" {
            let relative = String(url.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1))
            out.append((relative, try String(contentsOf: url, encoding: .utf8)))
        }
        return out.sorted { $0.0 < $1.0 }
    }

    /// The service process changes its live environment at a start (`LoginPath.apply`) while socket threads run, so its
    /// code reads the copy taken when the process started (`ServiceEnvironment.atStart`). The live block is read in three
    /// places, each the start itself or before any socket: the copy's own definition, `apply`'s `getenv` of the one
    /// variable it is about to set, and `engine serve`'s tool lookup right after the `PATH` is set. (`Install/` is the
    /// app's and the CLI's client side, never the service's request threads.)
    @Test func theServiceReadsTheEnvironmentItStartedWith() throws {
        let live = #"ProcessInfo\.processInfo\.environment|\bgetenv\("#
        func count(_ text: String) -> Int { Self.code(text).matches(of: try! Regex(live)).count }
        var found: [String: Int] = [:]
        for (path, text) in try Self.swiftFiles(under: "Sources/BrahmaService") where !path.hasPrefix(Self.installDir) {
            let n = count(text)
            if n > 0 { found[path] = n }
        }
        #expect(found == ["Sources/BrahmaService/ServiceEnvironment.swift": 1, "Sources/BrahmaService/LoginPath.swift": 1], "\(found)")
        // `engine serve`: the commands' accessor (read by commands, and by serve before the service exists) and the tools.
        let serve = try String(contentsOf: Self.root.appending(path: "Sources/brahma/EngineCommands.swift"), encoding: .utf8)
        #expect(count(serve) == 2, "a new reader of the live environment in the engine commands: is it on a request's thread?")
        #expect(Self.code(serve).contains("ServiceEnvironment.atStart"))
    }

    /// Only `Install/` reaches launchd; outside it a mention is on the reviewed list, and only the canary cleanup (and the
    /// constant's own definition) names the fixed tool.
    @Test func launchctlOnlyInInstall() throws {
        var mentions: [String] = [], invocations: [String] = []
        var seen = Set<String>()
        for (path, text) in try Self.swiftFiles(under: "Sources") where !path.hasPrefix(Self.installDir) {
            let code = Self.code(text)
            guard code.range(of: Self.mention, options: .regularExpression) != nil else { continue }
            seen.insert(path)
            if Self.launchdMentions[path] == nil { mentions.append(path) }
            let invokes = code.range(of: Self.invocation, options: .regularExpression) != nil
            if invokes, !["Sources/BrahmaCore/Safety/CanaryProbeSet.swift", "Sources/BrahmaSafety/Process/ToolPaths.swift"].contains(path) {
                invocations.append(path)
            }
        }
        #expect(mentions.isEmpty, "launchd is reached only through Sources/BrahmaService/Install/ (ServiceInstaller): \(mentions)")
        #expect(invocations.isEmpty, "launchctl runs only in the installer and the canary cleanup: \(invocations)")
        let stale = Set(Self.launchdMentions.keys).subtracting(seen)
        #expect(stale.isEmpty, "an allowlisted file no longer mentions launchd: drop it (and lower GuardAllowlistTests): \(stale.sorted())")
        // The installer itself is there and is what runs the tool.
        let install = try Self.swiftFiles(under: Self.installDir).map { Self.code($0.text) }.joined(separator: "\n")
        #expect(install.contains("ToolPaths.fixedLaunchctl"))
    }

    @Test func theGuardSeesEverySpelling() {
        for source in ["try Spawn.run(ToolPaths.fixedLaunchctl, [\"list\"])", "let p = \"/bin/launchctl\"", "SMAppService.mainApp",
                       "run([\"bootstrap gui/501\", plist])", "import ServiceManagement", "let t = \"gui/\" + uid", "LAUNCHCTL"] {
            #expect(Self.code(source).range(of: Self.mention, options: .regularExpression) != nil, "\(source)")
        }
        #expect(Self.code("// launchctl in a comment\n/* SMAppService */ let x = 1").range(of: Self.mention, options: .regularExpression) == nil)
        #expect("let l = SystemLaunchctl()".range(of: Self.invocation, options: .regularExpression) != nil)
    }

    /// No test reaches launchd or the owner's `~/Library/LaunchAgents` through the service installer: no test builds the real
    /// `SystemLaunchctl` or names the owner's LaunchAgents directory; every `ServiceInstaller(` a test builds is handed a
    /// `launchctl:` and a `launchAgents:`; every `brahma` the CLI tests start carries the unmanaged switch (whose installer
    /// never asks launchd), and the launchers check it.
    @Test func testsNeverReachLaunchd() throws {
        var offenders: [String] = []
        let tests = try Self.swiftFiles(under: "Tests")
        for (path, text) in tests where !path.hasSuffix("/ServiceGuardTests.swift") {
            let code = Self.code(text)
            for needle in ["SystemLaunchctl", "userLaunchAgents", "launchctl: nil"] where code.contains(needle) {
                offenders.append("\(path): \(needle)")
            }
            // SVC-7 review fix 5: every spelling of the initializer (`ServiceInstaller(`, `ServiceInstaller.init(`, and `.init(`
            // or `.init` handed where the type is named, `let x: ServiceInstaller = .init(…)`).
            for name in ["ServiceInstaller(", "ServiceInstaller.init("] {
                for call in Self.calls(of: name, in: code) where !(call.contains("launchctl:") && call.contains("launchAgents:")) {
                    offenders.append("\(path): \(call.prefix(80))")
                }
            }
            if code.range(of: #"ServiceInstaller\s*\??\s*=\s*\.init\b|ServiceInstaller\s*\.\s*init\b(?!\s*\()"#, options: .regularExpression) != nil {
                offenders.append("\(path): ServiceInstaller made through `.init` without its arguments in view")
            }
        }
        #expect(offenders.isEmpty, "tests use FakeLaunchctl and a scratch LaunchAgents directory: \(offenders)")
        let support = try #require(tests.first { $0.path == "Tests/BrahmaCLITests/CLITestSupport.swift" }?.text)
        #expect(support.contains("UnmanagedLauncher.environmentSwitch: \"1\""), "cliEnvironment sets the unmanaged switch")
        // SVC-7 review fix 5: BrahmaCoreTests' launchers (`cliEnvironment`) and the CLI goldens' runner carry it too.
        let coreSupport = try #require(tests.first { $0.path == "Tests/BrahmaCoreTests/TestSupport.swift" }?.text)
        #expect(coreSupport.contains("\"BRAHMA_ENGINE_UNMANAGED\": \"1\""), "BrahmaCoreTests' cliEnvironment sets the unmanaged switch")
        let freeze = try #require(tests.first { $0.path == "Tests/BrahmaCLITests/CLIOutputFreezeTests.swift" }?.text)
        #expect(freeze.contains("environment[UnmanagedLauncher.environmentSwitch] = \"1\""), "CLIOutputFreezeTests.run sets it")
        let launchers = try #require(tests.first { $0.path == "Tests/BrahmaCLITests/EngineServeCommandTests.swift" }?.text)
        #expect(launchers.components(separatedBy: "env[UnmanagedLauncher.environmentSwitch] == \"1\"").count - 1 == 2,
                "runBrahma and ServeProcess refuse an environment without the switch")
    }

    /// SVC-7 review fix 5: the runtime backstop. `SystemLaunchctl` refuses (before it would spawn anything) in a test process,
    /// under `scripts/test.sh`, and for a data home in a test scratch root, so a `brahma` a test starts cannot reach launchd
    /// either. Only the pure check is called here: nothing in a test builds a `SystemLaunchctl`.
    @Test func launchctlRefusesInsideTests() {
        #expect(SystemLaunchctl.testRefusal() != nil, "this test process")
        let plain = ["HOME": "/Users/x", "PATH": "/usr/bin:/bin"]
        #expect(SystemLaunchctl.testRefusal(environment: plain, processName: "brahma") == nil, "the owner's own brahma")
        #expect(SystemLaunchctl.testRefusal(environment: plain, processName: "xctest") != nil)
        #expect(SystemLaunchctl.testRefusal(environment: plain, processName: "swiftpm-testing-helper") != nil)
        #expect(SystemLaunchctl.testRefusal(environment: plain.merging(["BRAHMA_TEST_TIER": "unit"]) { $1 }, processName: "brahma") != nil)
        #expect(SystemLaunchctl.testRefusal(environment: plain.merging(["XCTestConfigurationFilePath": "/x"]) { $1 }, processName: "brahma") != nil)
        for home in ["/var/folders/x/T/brahma-test-123/BrahmaCLITests/t1/home", "/Users/x/.brahma-test-77/BrahmaServiceTests/h"] {
            #expect(SystemLaunchctl.testRefusal(environment: plain.merging(["BRAHMA_HOME": home]) { $1 }, processName: "brahma") != nil, "\(home)")
        }
        #expect(SystemLaunchctl.testRefusal(environment: plain.merging(["BRAHMA_HOME": "/Users/x/BrahmaHome"]) { $1 }, processName: "brahma") == nil)
    }

    @Test func theGuardSeesEveryInitializerSpelling() {
        let pattern = #"ServiceInstaller\s*\??\s*=\s*\.init\b|ServiceInstaller\s*\.\s*init\b(?!\s*\()"#
        for source in ["let i: ServiceInstaller = .init(paths: p)", "let i: ServiceInstaller? = .init(paths: p)", "let make = ServiceInstaller.init"] {
            #expect(source.range(of: pattern, options: .regularExpression) != nil, "\(source)")
        }
        #expect(Self.calls(of: "ServiceInstaller.init(", in: "ServiceInstaller.init(paths: p)") == ["ServiceInstaller.init(paths: p)"])
    }

    /// The text of each `name…)` call in `code`, parentheses balanced.
    static func calls(of name: String, in code: String) -> [String] {
        var out: [String] = []
        var search = code.startIndex
        while let start = code.range(of: name, range: search..<code.endIndex) {
            var depth = 1, i = start.upperBound
            while i < code.endIndex, depth > 0 {
                if code[i] == "(" { depth += 1 } else if code[i] == ")" { depth -= 1 }
                i = code.index(after: i)
            }
            out.append(String(code[start.lowerBound..<i]))
            search = i
        }
        return out
    }
}
