import Testing
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

/// Plan P Task 3: the Seatbelt tests that bind real ports or run whole toolchain builds (process tier, serialized). Security
/// tests: they run in `scripts/test.sh process` and `all`. The unit siblings: `SeatbeltProfileLoopbackTests.rendersOwnPortsOnly`
/// (the profile line that allows only the run's own port) and the rest of `SeatbeltRunnerTests` (toolchain read scopes).
@Suite(.scratch, .serialized, .processTier, .enabled(if: Toolchain.seatbeltAvailable, "no /usr/bin/sandbox-exec"))
struct SeatbeltRunnerProcessTests {
    /// The run may listen on its own port and on no other. Load-tolerant without weakening: ports come from the kernel (bound
    /// to port 0) but anything on the machine can take one between that probe and nc's bind, so an attempt where nc reports
    /// the address taken or unavailable (not a sandbox denial) is retried with a fresh pair, a bounded number of times. No
    /// fixed sleeps: the client retries until the listener is up (bounded), and the other-port listener is waited on until it
    /// exits (bounded; one still listening at the bound did bind).
    @Test func loopbackListenOnlyOwnPorts() async throws {
        let h = try SeatbeltRunnerTests.homeDir(); defer { SeatbeltRunnerTests.remove(h) }
        let w = try SeatbeltRunnerTests.mkdir(h.appending(path: "w"))
        let raced = ["Address already in use", "Can't assign requested address"]
        var last = ""
        var strangers = 0
        for _ in 0..<20 {
            // Plan P Task 3: a per-run nonce, so a connection from outside (another test process's client) that reaches our
            // listener is told from ours: a listener that exits 0 without the nonce is retried, at most 3 times.
            let nonce = "hello-\(UUID().uuidString.prefix(8))"
            let port = try SeatbeltRunnerTests.freePortPair()
            let p = SeatbeltRunnerTests.policy(writable: [w], network: .loopbackListen(allow: [], ports: [port]))
            let command = """
            rm -f got.txt own.err other.err
            nc -l 127.0.0.1 \(port) > got.txt 2> own.err & S=$!
            i=0; until echo \(nonce) | nc -w 3 127.0.0.1 \(port) 2>/dev/null; do
              i=$((i+1)); if [ $i -ge 600 ] || ! kill -0 $S 2>/dev/null; then echo OWN-NOT-REACHED; break; fi; sleep 0.1
            done
            wait $S; echo "own-exit=$?"; cat got.txt; cat own.err
            nc -l 127.0.0.1 \(port + 1) 2> other.err & N=$!
            i=0; while kill -0 $N 2>/dev/null && [ $i -lt 600 ]; do i=$((i+1)); sleep 0.1; done
            if kill -0 $N 2>/dev/null; then kill $N; echo BOUND-OTHER; else wait $N; echo "other-exit=$?"; fi
            cat other.err
            """
            let (outcome, text) = try await SeatbeltRunnerTests.run(command, p, timeout: .seconds(300))
            last = text
            if raced.contains(where: { text.contains($0) }) { continue }       // a port taken from outside: a fresh pair
            if text.contains("own-exit=0") && !text.contains(nonce) && strangers < 3 { strangers += 1; continue }
            #expect(outcome.exitCode == 0, "\(text)")
            #expect(text.contains("hello") && text.contains(nonce) && text.contains("own-exit=0"), "own port not usable: \(text)")
            #expect(!text.contains("BOUND-OTHER"), "bound a port it was not given: \(text)")
            #expect(text.contains("other-exit=") && !text.contains("other-exit=0") && text.contains("Operation not permitted"),
                    "the other port's bind was not refused by the sandbox: \(text)")
            return
        }
        Issue.record("every port pair was taken from outside the sandbox: \(last)")
    }


    @Test(.timeLimit(.minutes(6)), .enabled(if: Toolchain.xcodeAvailable))
    func swiftBuildAndXcodebuildUnderToolchain() async throws {
        let h = try SeatbeltRunnerTests.homeDir(); defer { SeatbeltRunnerTests.remove(h) }
        let pkg = try SeatbeltRunnerTests.mkdir(h.appending(path: "pkg"))
        let cache = try SeatbeltRunnerTests.mkdir(h.appending(path: ".brahma/cache/shared"))
        try SeatbeltRunnerTests.file(pkg.appending(path: "Package.swift"), """
        // swift-tools-version: 5.9
        import PackageDescription
        let package = Package(name: "Hello", platforms: [.macOS(.v13)], targets: [.executableTarget(name: "Hello")])
        """)
        try SeatbeltRunnerTests.file(pkg.appending(path: "Sources/Hello/main.swift"), "print(\"hello from the sandbox\")\n")
        let swiftpmCache = SeatbeltRunnerTests.realHome.appending(path: "Library/Caches/org.swift.swiftpm")
        let before = try? FileManager.default.attributesOfItem(atPath: swiftpmCache.path)[.modificationDate] as? Date
        var env = SeatbeltRunnerTests.env
        env["DEVELOPER_DIR"] = Toolchain.developerDir
        let p = SeatbeltRunnerTests.policy(writable: [pkg, cache], readable: [h], toolchain: true)
        // SwiftPM sandboxes its manifest with sandbox-exec, which cannot nest inside Seatbelt: inside Brahma's sandbox SwiftPM
        // runs with its own turned off (`--disable-sandbox`). Its atomic writes stage in the per-user temp dir
        // (`TemporaryItems/NSIRD_swift-build_…`), which the toolchain policy allows; nothing under the owner's ~/Library.
        let (build, buildText) = try await SeatbeltRunnerTests.run("swift build --disable-sandbox --cache-path .build/cache > build.log 2>&1; s=$?; tail -40 build.log; exit $s",
                                                     p, timeout: .seconds(150), env: env)
        #expect(build.exitCode == 0, "swift build failed under the toolchain policy:\n\(buildText.suffix(3000))")
        // xcodebuild builds an Xcode PROJECT (resolving a SwiftPM package needs to write the owner's ~/Library SwiftPM cache,
        // which stays denied — the check-author guidance says to build projects with `-project`, not Swift packages). Its
        // build service stages atomic writes in `TemporaryItems/NSIRD_(xcodebuild|SWBBuildService)_…`, which the policy allows.
        let proj = try SeatbeltRunnerTests.xcodeProject(in: try SeatbeltRunnerTests.mkdir(h.appending(path: "proj")))
        let xp = SeatbeltRunnerTests.policy(writable: [proj, cache], readable: [h], toolchain: true)
        let (xcode, xcodeText) = try await SeatbeltRunnerTests.run(
            "xcodebuild -project Hello.xcodeproj -scheme Hello -destination 'platform=macOS' -derivedDataPath .build/dd build > xc.log 2>&1; s=$?; tail -40 xc.log; exit $s",
            xp, cwd: proj, timeout: .seconds(150), env: env)
        #expect(xcode.exitCode == 0 && xcodeText.contains("BUILD SUCCEEDED"), "xcodebuild failed under the toolchain policy:\n\(xcodeText.suffix(3000))")
        let after = try? FileManager.default.attributesOfItem(atPath: swiftpmCache.path)[.modificationDate] as? Date
        #expect(before == after, "the owner's SwiftPM cache was written")
        // Without the toolchain allowances the build cannot run.
        try? FileManager.default.removeItem(at: pkg.appending(path: ".build"))
        let (bare, _) = try await SeatbeltRunnerTests.run("swift build --disable-sandbox --cache-path .build/cache", SeatbeltRunnerTests.policy(writable: [pkg, cache], readable: [h]),
                                           timeout: .seconds(120), env: env)
        #expect(bare.exitCode != 0)
    }


    /// I1: a normal Swift package builds in a check's checkout under the new read scope (the workspace listed, `.brahma`
    /// hidden, the Claude temp places denied).
    @Test(.timeLimit(.minutes(6)), .enabled(if: Toolchain.xcodeAvailable))
    func swiftBuildChecksStillWorkUnderTheCheckReadScope() async throws {
        let ws = try SeatbeltRunnerTests.homeDir(); defer { SeatbeltRunnerTests.remove(ws) }
        let home = try tempDir().resolvedForSandbox.appending(path: "home")
        let checkout = home.appending(path: "run/checkouts/r1")
        try FileManager.default.createDirectory(at: checkout.deletingLastPathComponent(), withIntermediateDirectories: true)
        try SeatbeltRunnerTests.file(ws.appending(path: "Package.swift"), """
        // swift-tools-version: 5.9
        import PackageDescription
        let package = Package(name: "Hello", platforms: [.macOS(.v13)], targets: [.executableTarget(name: "Hello")])
        """)
        try SeatbeltRunnerTests.file(ws.appending(path: "Sources/Hello/main.swift"), "print(\"hello from the check\")\n")
        try SeatbeltRunnerTests.file(ws.appending(path: ".brahma/labs/other/s"), "lab-secret")
        _ = try GitFixture.plainGit(["init", "-q", "-b", "main"], in: ws)
        _ = try GitFixture.plainGit(["add", "Package.swift", "Sources"], in: ws)
        _ = try GitFixture.plainGit(["commit", "-q", "-m", "package"], in: ws)
        _ = try GitFixture.plainGit(["worktree", "add", "--quiet", "--detach", checkout.path, "HEAD"], in: ws)
        var b = SeatbeltRunnerTests.baseline(engineHomes: [home])
        b.companyWorkspaces = [ws]
        var env = SeatbeltRunnerTests.env
        env["DEVELOPER_DIR"] = Toolchain.developerDir
        let p = SeatbeltRunnerTests.policy(writable: [checkout], readable: [ws], toolchain: true)
        ScratchScope.current?.allowExecutable(named: "Hello")   // the product of the build under test
        let (build, text) = try await SeatbeltRunnerTests.run("swift build --disable-sandbox --cache-path .build/cache > build.log 2>&1; s=$?; tail -40 build.log; "
                                               + "[ $s -eq 0 ] && .build/debug/Hello; exit $s", p, runner: SeatbeltRunnerTests.runner(b), timeout: .seconds(240), env: env)
        #expect(build.exitCode == 0, "swift build failed under the check read scope:\n\(text.suffix(3000))")
        #expect(text.contains("hello from the check"))
    }

    /// The commands a check runs most work with lookups of their own, under the real baseline and with either toolchain: git,
    /// clang, make, a Swift package's build and (with Xcode) its tests, none of them with a warning about xcrun's cache; and the
    /// lookups they kept lie under the run's own TMPDIR. `swift test` runs with SwiftPM's native build system: the newer one
    /// makes a folder of its own in the user temp folder for a test bundle (`swbuild.tmp.*`), which no check may write, and
    /// with the Command Line Tools alone the native one finds no Testing module.
    @Test(.timeLimit(.minutes(8)), arguments: ["/Library/Developer/CommandLineTools", Toolchain.developerDir])
    func toolchainCommandsWorkWithTheirOwnLookups(developerDir: String) async throws {
        guard FileManager.default.isExecutableFile(atPath: developerDir + "/usr/bin/git") else { return }
        let h = try SeatbeltRunnerTests.homeDir(); defer { SeatbeltRunnerTests.remove(h) }
        let pkg = h.appending(path: "pkg")
        try Self.helloPackage(in: pkg)
        var env = SeatbeltRunnerTests.env
        env["DEVELOPER_DIR"] = developerDir
        let policy = SeatbeltRunnerTests.policy(writable: [pkg], readable: [h], toolchain: true)
        let tests = developerDir == Toolchain.developerDir
            ? [("swift test", "swift test --disable-sandbox --cache-path .build/cache --build-system native")] : []
        let (script, names) = Self.steps(tests)
        let (outcome, text) = try await SeatbeltRunnerTests.run(script + "ls -d \"$TMPDIR/xcrun_db\"\n", policy, timeout: .seconds(420), env: env)
        for name in names { #expect(text.contains("STEP \(name): 0,"), "\(name) failed under \(developerDir):\n\(text.suffix(4000))") }
        #expect(!text.lowercased().contains("couldn't create cache file"), "\(text.suffix(4000))")
        #expect(outcome.exitCode == 0 && text.contains("\(pkg.path)/.brahma-tmp/xcrun_db"), "\(text.suffix(4000))")
        if ProcessInfo.processInfo.environment["BRAHMA_TEST_TIMES"] == "1" { print("LOOKUPS \(developerDir)\n\(text)") }
    }

    /// A Swift package with a target and a test, a C file and a Makefile in `pkg`.
    static func helloPackage(in pkg: URL) throws {
        try SeatbeltRunnerTests.file(pkg.appending(path: "Package.swift"), """
        // swift-tools-version: 5.9
        import PackageDescription
        let package = Package(name: "Hello", platforms: [.macOS(.v14)], targets: [.target(name: "Hello"), .testTarget(name: "HelloTests", dependencies: ["Hello"])])
        """)
        try SeatbeltRunnerTests.file(pkg.appending(path: "Sources/Hello/Hello.swift"), "public func hello() -> String { \"hello\" }\n")
        try SeatbeltRunnerTests.file(pkg.appending(path: "Tests/HelloTests/HelloTests.swift"),
                                     "import Testing\nimport Hello\n@Test func says() { #expect(hello() == \"hello\") }\n")
        try SeatbeltRunnerTests.file(pkg.appending(path: "main.c"), "#include <stdio.h>\nint main(void) { puts(\"c hello\"); return 0; }\n")
        try SeatbeltRunnerTests.file(pkg.appending(path: "Makefile"), "made: main.c\n\tcc main.c -o made\n")
        ScratchScope.current?.allowExecutable(named: "made")   // the products of the builds under test
        ScratchScope.current?.allowExecutable(named: "byclang")
    }

    /// A script that runs git, clang, make, `swift build` and `more` in the current folder, each reported as
    /// `STEP <name>: <status>, <ms> ms` with the end of its output when it failed; and their names.
    static func steps(_ more: [(String, String)]) -> (script: String, names: [String]) {
        let steps = [("git", "git init -q . && git add main.c && git -c user.name=a -c user.email=a@b.c commit -q -m one && git status --short"),
                     ("clang", "clang main.c -o byclang && ./byclang"), ("make", "make made && ./made"),
                     ("swift build", "swift build --disable-sandbox --cache-path .build/cache")] + more
        let script = "ms() { /usr/bin/perl -MTime::HiRes=time -e 'printf \"%d\", time()*1000'; }\n"
            + steps.map { "a=$(ms); ( \($0.1) ) > step.log 2>&1; s=$?; b=$(ms); echo \"STEP \($0.0): $s, $((b-a)) ms\"; "
                + "[ $s -eq 0 ] || tail -30 step.log; grep -i 'xcrun\\|cache file' step.log\n" }.joined()
        return (script, steps.map(\.0))
    }
}
