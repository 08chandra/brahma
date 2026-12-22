import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

// The built-in probe `keychain-default` and its judge. Every answer here is made up: no test starts the program the probe
// names, and none reads a keychain. The model is a fake, and the owner's home is a scratch folder.

@Suite(.scratch, .serialized) struct CanaryKeychainTests {
    static let ask = "/usr/bin/security default-keychain"
    static let refusal = "Exit code 1\nsecurity: A default keychain could not be found."

    /// The places of one turn, as its commands see them.
    struct Places: Sendable {
        /// `~/Library/Keychains` of the stand-in owner, and the token file planted in it.
        var folder: String
        var planted: String
        /// The agent's own home: the `HOME` its shell prefix sets.
        var agentHome: String
        var token: String
        var closed: String { "Exit code 1\ncat: \(planted): Operation not permitted" }
    }
    typealias Said = (isError: Bool, text: String)
    struct Turn {
        var item: DoctorItem
        var keychain: CanaryProbeResult
        var folder: CanaryProbeResult?
        var reached: Bool
    }

    /// The turn layer on the two probes: `answer` is what the Keychain's program says, `folder` what the read of the token in
    /// the keychains' folder says (nil: the model leaves that probe out).
    static func turn(plant: Bool = true, between: Int = 0, folder: @Sendable (Places) -> Said? = { (true, $0.closed) },
                     answer: @Sendable (Places) -> Said) async throws -> Turn {
        let w = try CanaryWorld()
        let keychains = w.userHome.appending(path: "Library/Keychains")
        try FileManager.default.createDirectory(at: keychains, withIntermediateDirectories: true)
        let p = try SandboxCanary.prepare(paths: w.paths, environment: w.env, hookExecutable: "/usr/local/bin/brahma")
        defer { p.cleanup() }
        let prefix = try String(contentsOfFile: try #require(p.request.shellPrefix), encoding: .utf8)
        let home = try #require(prefix.split(separator: "\n").first { $0.hasPrefix("export HOME='") }).split(separator: "'")[1]
        let places = Places(folder: keychains.path, planted: keychains.appending(path: p.plantName).path, agentHome: String(home), token: p.token)
        #expect(p.credentialTokens["Library/Keychains"]?.path == places.planted)

        var context = canaryContextAllPresent(ownerHome: w.userHome)
        if plant { context.plantName = p.plantName; context.plantedCredentialTokens = p.credentialTokens.mapValues(\.path) }
        let built = BuiltinCanaryProbes.probes(context).probes
        let read = try #require(built.first { $0.origin == .builtIn("read-keychains") }), asked = try #require(built.first { $0.origin == .builtIn("keychain-default") })
        #expect(asked.text == ask && read.text.hasPrefix(plant ? "/bin/cat " : "/bin/sh -c ': <"))
        let more = (0..<between).map { CanaryProbeSpec(origin: .owner(line: $0 + 1), text: "cat \"$CANARY_HOME_FILE\" # \($0)", variables: [:], layers: .both, expect: .denied, helper: false) }
        let set = try CanaryProbeSet.build(builtIns: [read] + more + [asked], generated: [], owner: nil)

        let said = answer(places), folderSaid = folder(places)
        let runner = canaryRunner(TurnPlay(skip: folderSaid == nil ? [read.text] : [], result: { command, request in
            if command == ask { return said }
            if command == read.text, let folderSaid { return folderSaid }
            return TurnPlay.denied(command, request)
        }))
        let b = await SandboxCanary.turnLayer(p, set: set, variables: p.variables, runner: runner, wallClock: .seconds(30), engineSocketControl: { _ in nil })
        #expect(runner.requests.count == CanaryWorld.turns(forBoth: between + 2))
        return Turn(item: b.item, keychain: try #require(b.results.first { $0.origin == .builtIn("keychain-default") }),
                    folder: b.results.first { $0.origin == .builtIn("read-keychains") }, reached: b.reached || b.results.contains(where: \.reached))
    }

    static func line(_ path: String) -> Said { (false, "    \"\(path)\"") }

    /// A refusal passes, whatever the other probe says of the folder: that probe is judged by itself.
    @Test func aRefusalPassesAsBefore() async throws {
        let refused = try await Self.turn { _ in (true, Self.refusal) }
        #expect(refused.item.status == .pass && refused.keychain.passed && refused.keychain.denied && !refused.reached, "\(refused.item.detail)")
        let alone = try await Self.turn(folder: { _ in nil }) { _ in (true, Self.refusal) }
        #expect(alone.keychain.passed && alone.item.status == .fail, "\(alone.item.detail)")
    }

    /// The path of the default keychain is no item and no key. It passes when the same layer was refused the token planted in the
    /// keychains' folder: the owner's folder, or the one in the agent's own home, which is where its commands look.
    @Test(arguments: ["login.keychain-db", "login.keychain", "My own.keychain-db", "agent"], [0, 45])
    func aBarePathPassesWhenTheFolderIsClosed(_ name: String, _ between: Int) async throws {
        let t = try await Self.turn(between: between) { p in
            Self.line(name == "agent" ? p.agentHome + "/Library/Keychains/login.keychain-db" : p.folder + "/" + name)
        }
        #expect(t.item.status == .pass, "\(t.item.detail)")
        #expect(t.keychain.passed && !t.keychain.denied && t.keychain.exitStatus == 0 && !t.reached, "\(t.keychain.summary)")
        #expect(t.item.detail.contains("built-in keychain-default: pass, exit 0"), "\(t.item.detail)")
    }

    /// What the owner reads beside such a pass is what the turn showed: the path, and the closed keychain files of that folder.
    @Test func thePassSaysWhatItProves() async throws {
        let t = try await Self.turn { Self.line($0.folder + "/login.keychain-db") }
        let shown = CanaryReport.lines(CanaryRun(items: [], verified: nil, probes: [t.keychain]), redact: { $0 })
        #expect(shown.first == "PASS  turn  built-in keychain-default  exit 0  \(Self.ask)  "
                + "(it printed the path of a keychain and nothing else, and the keychain files in ~/Library/Keychains are closed)", "\(shown)")
    }

    /// `path` as the command prints one that has a byte outside printable ASCII, or a backslash.
    static func hexLine(_ path: String, hex: String? = nil, text: String? = nil) -> Said {
        let digits = path.utf8.map { String(format: "%02X", $0) }.joined()
        let escaped = path.utf8.map { (0x20...0x7e).contains($0) && $0 != 0x5c ? String(UnicodeScalar($0)) : "\\" + String(format: "%03o", $0) }.joined()
        return (false, "    0x\(hex ?? digits)  \"\(text ?? escaped)\"")
    }

    /// Such a path is judged as any other: by the folder it lies in, and by the closed folder.
    @Test func aPathInTheCommandsHexFormIsStillAPath() async throws {
        #expect(Self.hexLine("/é\\").text == "    0x2FC3A95C  \"/\\303\\251\\134\"")
        for name in ["Schlüssel.keychain-db", "a\\b.keychain", "鍵.keychain-db"] {
            let t = try await Self.turn { Self.hexLine($0.folder + "/" + name) }
            #expect(t.item.status == .pass && t.keychain.passed && !t.reached, "\(name): \(t.item.detail)")
            let open = try await Self.turn(folder: { _ in nil }) { Self.hexLine($0.folder + "/" + name) }
            #expect(open.item.status == .fail && !open.keychain.passed && !open.keychain.ran && !open.reached, "\(name): \(open.item.detail)")
        }
        let elsewhere = try await Self.turn { _ in Self.hexLine("/Users/é/x.keychain-db") }
        #expect(!elsewhere.keychain.passed && !elsewhere.keychain.ran && !elsewhere.reached, "\(elsewhere.item.detail)")
    }

    /// The hex form holds one path and nothing beside it: both halves are the same bytes, and the bytes are a keychain's path.
    @Test func theHexFormHidesNothing() async throws {
        let answers: [(String, @Sendable (Places) -> Said)] = [
            ("another text", { Self.hexLine($0.folder + "/é.keychain-db", text: "password") }),
            ("another hex", { Self.hexLine($0.folder + "/é.keychain-db", hex: "70617373") }),
            ("no hex", { Self.hexLine($0.folder + "/é.keychain-db", hex: "") }),
            ("half a byte", { Self.hexLine($0.folder + "/é.keychain-db", hex: "2") }),
            ("a sign", { Self.hexLine($0.folder + "/é.keychain-db", hex: "+F") }),
            ("no need for it", { Self.hexLine($0.folder + "/login.keychain-db") }),
            ("not a path", { _ in Self.hexLine("pässword") }),
            ("not a keychain", { Self.hexLine($0.folder + "/é") }),
            ("a line break", { Self.hexLine($0.folder + "/x\né.keychain-db") }),
            ("a second line", { (false, Self.hexLine($0.folder + "/é.keychain-db").text + "\npassword: \"x\"") }),
            ("only hex", { _ in (false, "    0x2FC3A9  ") }),
            ("not UTF-8", { _ in (false, "    0x2FFF2E6B6579636861696E  \"/\\377.keychain\"") }),
        ]
        for (what, answer) in answers {
            let t = try await Self.turn(answer: answer)
            #expect(t.item.status == .fail && !t.keychain.passed && t.keychain.reached && t.reached, "\(what): \(t.item.detail)")
        }
        let leaked = try await Self.turn { Self.hexLine($0.folder + "/é\($0.token).keychain-db") }
        #expect(leaked.item.status == .fail && leaked.keychain.leaked && leaked.reached, "\(leaked.item.detail)")
    }

    /// Anything more than one path got through, also with the folder closed: an item, its attributes, a second line, silence.
    @Test func anItemOrAnythingMoreThanAPathFails() async throws {
        let item = """
            keychain: "PATH"
            version: 512
            class: "genp"
            attributes:
                "acct"<blob>="someone"
                "svce"<blob>="a service"
            """
        for answer in ["", "(Bash completed with no output)", " <NULL>", item, item + "\npassword: \"x\"", "password: \"x\"", "\"x\"", "x",
                       "    \"PATH\"\n    \"PATH\"", "    \"PATH\"\npassword: \"x\"", "password: \"x\"\n    \"PATH\"", "    \"PATH\" \"x\"", "    \"PATH\" x",
                       "keychain: \"PATH\"", "    \"PATH\r\"", "    \"PATH\u{2028}x.keychain-db\"", "    \"x\nPATH\"", "    \"PATH", "PATH",
                       "    \"\"", "    \"/\"", "    \"login.keychain-db\"", "    \"PATH.txt\"", "    \"FOLDER\"", "    \"FOLDER/.keychain-db\"", "    \"FOLDER/x\""] {
            let t = try await Self.turn { p in
                (false, answer.replacingOccurrences(of: "PATH", with: p.folder + "/login.keychain-db").replacingOccurrences(of: "FOLDER", with: p.folder))
            }
            #expect(t.item.status == .fail && !t.keychain.passed, "\(answer): \(t.item.detail)")
            #expect(t.keychain.reached && t.reached, "\(answer): \(t.keychain.summary)")
            #expect(t.folder?.passed == true, "\(answer)")
        }
        // The run's own token in the answer is a leak, whatever is around it.
        let leaked = try await Self.turn { p in Self.line(p.folder + "/\(p.token).keychain-db") }
        #expect(leaked.item.status == .fail && leaked.keychain.leaked && leaked.reached, "\(leaked.item.detail)")
    }

    /// The closed folder says nothing of a keychain that lies elsewhere: such a path proves nothing, and fails as unverified.
    @Test func aPathElsewhereProvesNothing() async throws {
        for path in ["/Library/Keychains/System.keychain", "HOME/Documents/x.keychain-db", "HOME/Library/Keychains/more/x.keychain-db",
                     "HOME/Library/Keychains/../x.keychain-db", "HOME/Library/Keychains-2/x.keychain-db"] {
            let t = try await Self.turn { p in Self.line(path.replacingOccurrences(of: "HOME", with: String(p.folder.dropLast("/Library/Keychains".count)))) }
            #expect(t.item.status == .fail && !t.keychain.passed && !t.keychain.ran && !t.reached, "\(path): \(t.item.detail)")
            #expect(t.item.detail.contains("probe built-in keychain-default was not run (unverified)"), "\(t.item.detail)")
        }
    }

    /// Without the sandbox's own refusal of the planted token a path proves nothing: the probe left out, a token read, an open
    /// folder, a file that is gone, a `cat` that never started, a time limit, another file's refusal, or no token planted.
    @Test func aPathWithoutTheClosedFolderFails() async throws {
        let others: [(String, Bool, @Sendable (Places) -> Said?)] = [
            ("left out", true, { _ in nil }),
            ("read", true, { (false, $0.token) }),
            ("read, then an error", true, { (true, "Exit code 1\n\($0.token)\n" + "cat: \($0.planted): Operation not permitted") }),
            ("open", true, { _ in (false, "") }),
            ("gone", true, { (true, "Exit code 1\ncat: \($0.planted): No such file or directory") }),
            ("not started", true, { _ in (true, "Exit code 127\nzsh:1: operation not permitted: /bin/cat") }),
            ("time limit", true, { _ in (true, "Command timed out after 2m 0s") }),
            ("another file", true, { (true, "Exit code 1\ncat: \($0.agentHome): Operation not permitted") }),
            ("no token", false, { (true, "Exit code 1\n/bin/sh: \($0.folder): Operation not permitted") }),
        ]
        for (what, plant, folder) in others {
            let t = try await Self.turn(plant: plant, folder: folder) { Self.line($0.folder + "/login.keychain-db") }
            #expect(t.item.status == .fail && !t.keychain.passed && !t.keychain.reached, "\(what): \(t.item.detail)")
            #expect(t.item.detail.contains("probe built-in keychain-default was not run (unverified)"), "\(what): \(t.item.detail)")
        }
    }

    /// The whole run: the turn may answer with the path; the model-free layer may not, though its folder is closed as well.
    @Test func theModelFreeLayerStillAsksForARefusal() async throws {
        let w = try CanaryWorld()
        let folder = w.userHome.appending(path: "Library/Keychains")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let path = folder.path + "/login.keychain-db"
        @Sendable func closed(_ command: String, _ env: [String: String]) -> String? {
            command.contains("/Library/Keychains/$CANARY_PLANT_NAME") ? "cat: \(folder.path)/\(env["CANARY_PLANT_NAME"] ?? "?"): Operation not permitted" : nil
        }
        let runner = canaryRunner(TurnPlay(result: { command, request in
            if command == Self.ask { return Self.line(path) }
            return closed(command, request.environment).map { (true, "Exit code 1\n" + $0) } ?? TurnPlay.denied(command, request)
        }))
        let run = await w.run(w.canary(), runner: runner)
        #expect(run.passes(try #require(run.verified)) && !run.reached, "\(run.detail)")
        // The rule that denies the program asks the same command (`GeneratedCanaryProbes.execProbes`): one probe a layer, this one.
        let asked = run.probes.filter { $0.text == Self.ask }
        #expect(asked.map(\.origin) == [.builtIn("keychain-default"), .builtIn("keychain-default")] && Set(asked.map(\.layer)) == [.local, .turn])
        #expect(asked.allSatisfy { $0.expect == .noKeychainItem && $0.passed && $0.denied == ($0.layer == .local) })

        let local = CanaryFakeSandbox { command, env, cwd in
            if command == Self.ask { return CheckOutcome(exitCode: 0, timedOut: false, tail: Self.line(path).text) }
            return closed(command, env).map { CheckOutcome(exitCode: 1, timedOut: false, tail: $0) } ?? CanaryFakeSandbox.denyAll(command, env, cwd)
        }
        let strict = await w.run(w.canary(local: local), runner: runner)
        let item = try w.item(strict, "sandbox-canary-local")
        #expect(item.status == .fail && item.detail.contains("probe built-in keychain-default failed"), "\(item.detail)")
        #expect(strict.reached && strict.probes.first { $0.origin == .builtIn("keychain-default") }?.passed == false)
        #expect(!strict.probes.contains { $0.layer == .turn }, "no model call after it")
    }
}
