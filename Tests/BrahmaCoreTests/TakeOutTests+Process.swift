import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaSafety

/// `TakeOutTests` with a git that fails, call by call, and with a shell (process tier).
@Suite(.scratch, .processTier) struct TakeOutProcessTests {
    typealias Place = TakeOutPlace

    /// `killedAfter`: it did its work and could not say so. `deadFrom`: it and every later one fail.
    enum Mode: String, CaseIterable, Sendable { case fails, killedAfter, deadFrom }
    enum Scene: String, CaseIterable, Sendable { case mend, mendOnABranch, savedHead, restore }

    /// The engine's git, which misbehaves at the call that `dir/k` names and counts them in `dir/n`: one script for all of a walk (macOS
    /// examines every new executable), with no process of its own beside git.
    static func standIn(_ mode: Mode, _ dir: URL) throws -> String {
        let real = try ToolPaths.engine().get().git
        let act = switch mode {
        case .fails: "[ \"$n\" -eq \"$k\" ] && { echo 'fatal: stand-in' >&2; exit 128; }"
        case .killedAfter: "[ \"$n\" -eq \"$k\" ] && { '\(real)' \"$@\"; echo 'fatal: stand-in, killed after its work' >&2; exit 143; }"
        case .deadFrom: "[ \"$n\" -ge \"$k\" ] && { echo 'fatal: dead' >&2; exit 128; }"
        }
        return try FakeTools.bin(["git": """
            case " $* " in *" --version "*|*" version "*) exec '\(real)' "$@";; esac
            read -r n < '\(dir.path)/n'; read -r k < '\(dir.path)/k'; n=$((n + 1)); echo $n > '\(dir.path)/n'; echo "$n $*" >> '\(dir.path)/log'
            \(act.replacing("&& {", with: "&& { : > '\(dir.path)/hit';"))
            exec '\(real)' "$@"
            """]).path
    }
    static func called(_ dir: URL, _ k: Int) -> String {
        let log = (try? String(contentsOf: dir.appending(path: "log"), encoding: .utf8)) ?? ""
        return String(log.split(separator: "\n").first { $0.hasPrefix("\(k) ") }?.suffix(160) ?? "")
    }

    /// A place, what is done there, and the texts that may not get lost by it.
    func place(_ scene: Scene) throws -> (p: Place, own: [String], act: (Place) throws -> Void) {
        func commit(_ p: Place) throws { try p.m.write("own.txt", "the owner's\n", in: p.root); try p.git("add", "own.txt"); try p.git("commit", "-q", "-m", "own") }
        switch scene {
        case .mend, .mendOnABranch:
            let p = try Place(.hook, scene == .mend ? .editedAfterStaging : .onABranch)
            return (p, p.own, { try $0.takeOut() })
        case .savedHead:
            // The owner's commit stands on `main`, not recorded; the saved head comes back over it.
            let p = try Place(.hook)
            try p.adopt(p.base)
            let ref = try #require(try p.refs("refs/brahma/foreign/").first { $0.value == p.old }?.key)
            try commit(p)
            return (p, ["the owner's\n", "main's\n"], { try $0.takeOut(ref) })
        case .restore:
            var p = try Place(.hook)
            try commit(p)
            try p.stand(.halfDoneMerge)
            try p.store.recordMainCommit(companyId: p.m.company.id, commit: p.landed)
            return (p, p.own + ["the owner's\n"], { _ = try MainGuardTests().check($0.m) })
        }
    }

    /// Whatever git call fails: nothing of the owner's is lost or gone without a word, no planted file stays untold, `main` and its record come
    /// together again, no root that did not follow is taken for the owner's edits, and the same command goes through afterwards.
    @Test(.ownThread, arguments: Mode.allCases, Scene.allCases) func everyGitCallMayFail(_ mode: Mode, _ scene: Scene) throws {
        let (place, own, act) = try place(scene), saved = try Place.Saved(place), dir = try tempDir()
        var k = 0
        // (Each round lets go of its fixture's descriptors: a pool that lives as long as the case would gather thousands.)
        while try autoreleasepool(invoking: { try aFault(mode, scene, at: k + 1, saved.again(), own, act, dir) }) { k += 1 }
        #expect(k > 10, "the walk went through the calls: \(k)")
    }

    /// One round, with the fault at the `k`th call. False when there are fewer calls.
    private func aFault(_ mode: Mode, _ scene: Scene, at k: Int, _ p: Place, _ own: [String], _ act: (Place) throws -> Void, _ dir: URL) throws -> Bool {
        let bin = try Self.standIn(mode, dir)
        for (name, text) in ["n": "0\n", "k": "\(k)\n", "log": ""] { try text.write(to: dir.appending(path: name), atomically: false, encoding: .utf8) }
        // (The adopt before it left the engine with git's settings read.)
        if scene == .savedHead { _ = try p.main }
        var thrown = ""
        do { try CheckPinTests().with(git: bin, p.m) { try act(p) } } catch { thrown = "\(error)" }
        let calls = try #require(Int(try String(contentsOf: dir.appending(path: "n"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        let hit = dir.appending(path: "hit"), struck = FileManager.default.fileExists(atPath: hit.path)
        try? FileManager.default.removeItem(at: hit)
        try #require(struck == (calls >= k), "the stand-in failed at the call it was told to")
        guard calls >= k else { #expect(thrown.isEmpty, "without a fault: \(thrown)"); return false }
        let at: Comment = "\(mode) \(scene) at \(k), \(Self.called(dir, k)): \(thrown)"
        func lost() throws -> [String] { try p.lost(own) }
        func untold() throws -> Bool {
            try p.m.ws.engineNames(trackedBy: p.main).isEmpty && p.text(Place.Planted.hook.rawValue) != nil && !p.said().contains("post-checkout")
        }
        #expect(try lost().isEmpty && !untold(), at)
        // The engine goes on, with a git that works.
        for n in 1...2 { _ = try MainGuardTests().check(p.m, now: p.m.now.addingTimeInterval(Double(n) * 60)) }
        #expect(try p.main == p.company.mainCommit && lost().isEmpty && !untold(), at)
        let onMain = try p.git("symbolic-ref", "-q", "--short", "HEAD", allowFailure: true) == "main", holds = try p.company.mergeHold != nil
        if scene != .mend, onMain, try !p.git("status", "--porcelain").isEmpty {
            #expect(try holds && p.alerts().contains { $0.contains("did not follow") || $0.contains("still holds") }, at)
        }
        if holds {
            // As the alert says.
            let alerts = try p.alerts().joined(separator: "\n")
            if alerts.contains("is saved nowhere: commit it") {
                try p.git("add", "-A"); try p.git("commit", "-q", "-m", "kept"); try p.git("branch", "kept"); try p.git("reset", "-q", "--hard", p.company.mainCommit ?? "")
            }
            try p.git("reset", "-q", "--hard", "main")
            if alerts.contains("take out untracked files that are left") { try p.git("clean", "-q", "-fd") }
            try p.store.resumeMergeQueue(companyId: p.m.company.id, by: .owner, now: p.m.now)
        }
        // The owner does it again.
        if scene == .mend || scene == .mendOnABranch { try act(p); try p.expectMended(from: p.old, at) }
        if scene == .savedHead, try p.company.mainCommit == p.base || p.main == p.base { try act(p) }
        #expect(try p.m.ws.engineNames(trackedBy: p.main).isEmpty && p.main == p.company.mainCommit && lost().isEmpty, at)
        return true
    }

    /// Nothing local moves; the one line it prints brings the commit to a branch of the repository's.
    @Test(arguments: [false, true]) func withPullRequestsItPrintsOneLine(known: Bool) throws {
        let p = try Place(.hook, .staged)
        try p.m.exec("UPDATE company SET landing = 'pr', importedFrom = ? WHERE id = ?", [known ? "https://github.com/acme/site" : "/Users/x/site", p.m.company.id])
        let before = try p.look(), heads = try p.refs("refs/heads/")
        var told: [String] = []
        guard case .kept(let ref, let commit) = try p.takeOut(p.old, told: { told.append($0) }) else { Issue.record("moved"); return }
        #expect(try p.look() == before && p.refs("refs/heads/") == heads && p.company.mainCommit == p.old && p.text(Place.Planted.hook.rawValue) != nil)
        #expect(try p.refs("refs/brahma/take-out/") == [ref: commit] && p.git("rev-parse", "\(commit)^") == p.old && p.m.ws.engineNames(trackedBy: commit).isEmpty)
        let lines = told.joined(separator: "\n").split(separator: "\n").map(String.init), pushes = lines.filter { $0.hasPrefix("git ") }
        let line = try #require(pushes.first)
        let url = known ? "https://github.com/acme/site.git" : "https://github.com/OWNER/REPOSITORY.git"
        #expect(pushes.count == 1 && line.hasPrefix("git -C \(SecretGate.shellQuoted(p.root.path)) push \(url) \(ref):refs/heads/"), "\(lines)")
        #expect(lines.contains { $0.contains("open a pull request for that branch on GitHub") })
        guard known else { return }
        // The line, in the owner's shell, with a repository on this disk in GitHub's place.
        let bare = try tempDir().appending(path: "site.git")
        _ = try GitFixture.plainGit(["init", "-q", "--bare", "--template=", bare.path], in: p.root)
        let shell = Process(); shell.executableURL = URL(fileURLWithPath: "/bin/zsh"); shell.arguments = ["-f", "-c", line]; shell.currentDirectoryURL = try tempDir()
        shell.environment = ["PATH": CheckPinTests.path, "HOME": try tempDir().path, "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_COUNT": "1",
                             "GIT_CONFIG_KEY_0": "url.file://\(bare.path).insteadOf", "GIT_CONFIG_VALUE_0": url]
        shell.standardOutput = FileHandle.nullDevice; shell.standardError = FileHandle.nullDevice
        try shell.run(); TestReap.wait(shell, limit: TestReap.runLimit)
        let pushed = try GitFixture.plainGit(["for-each-ref", "--format=%(objectname) %(refname)", "refs/heads/"], in: bare, env: ["GIT_DIR": bare.path])
        #expect(shell.terminationStatus == 0 && pushed.hasPrefix("\(commit) refs/heads/") && !pushed.contains("\n"), "\(pushed)")
    }

    /// git that fails or hangs says nothing about where the root stands: it is not "detached", and no item is to blame.
    @Test(.ownThread, arguments: CheckPinTests.Fault.allCases) func whereTheRootStandsIsNeverGuessed(_ fault: CheckPinTests.Fault) throws {
        let p = try Place(.hook), next = try GitFixture(existing: p.root).plantCommit(parent: p.old, path: "n.txt", text: "n", message: "n")
        let act = fault == .hang ? "exec /bin/sleep 600" : "echo 'fatal: stand-in' >&2; exit 128"
        let dir = try CheckPinTests.standIn(cases: "*\" symbolic-ref --quiet HEAD \"*) \(act);;")
        let git = p.store.gitWorkspace(root: p.root, companyId: p.m.company.id)
        try CheckPinTests().with(git: dir, p.m) {
            var bounded = git; bounded.gitTimeout = CheckPinTests.bound
            #expect(throws: (any Error).self) { try bounded.rootBranch() }
            #expect(throws: MergeInfrastructureError.self) { try bounded.fastForwardMain(to: next) }
        }
        #expect(try git.rootBranch() == GitWorkspace.mainRef && p.main == p.old)
        try p.git("switch", "-q", "--detach")
        #expect(try git.rootBranch() == nil)
    }
}
