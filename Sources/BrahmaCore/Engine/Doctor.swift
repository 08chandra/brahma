import Foundation
import BrahmaSafety
import BrahmaEngineClient

public struct DoctorItem: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable { case pass, warn, fail }
    public var name: String
    public var status: Status
    public var detail: String

    public init(name: String, status: Status, detail: String) {
        self.name = name
        self.status = status
        self.detail = detail
    }
}

extension DoctorReport {
    /// The one order of two reports of which one comes from the database or another process: by `checkedAt`, which
    /// `Doctor.run` sets when the check begins. The service orders its own checks by their number instead, which no clock changes.
    package func isOlder(than other: DoctorReport) -> Bool { checkedAt < other.checkedAt }
}

public struct DoctorReport: Codable, Equatable, Sendable {
    public var cliVersion: String?
    public var items: [DoctorItem]
    public var checkedAt: Date
    /// `subscription_type` as the CLI reports it (`get_usage`, read by the mode-canary with no model call); nil until read.
    public var reportedSubscription: String? = nil
    /// The built-in agent types this CLI version lists (`initialize`): what `TurnAudit.initViolation` compares a turn's init `agents` with.
    public var builtinAgents: [String]? = nil
    /// The sub-agent gate record for this CLI version and profile (design §3.9): always false on the workspace profile.
    public var subagentGate: Bool? = nil

    public init(cliVersion: String?, items: [DoctorItem], checkedAt: Date, reportedSubscription: String? = nil,
                builtinAgents: [String]? = nil, subagentGate: Bool? = nil) {
        self.cliVersion = cliVersion
        self.items = items
        self.checkedAt = checkedAt
        self.reportedSubscription = reportedSubscription
        self.builtinAgents = builtinAgents
        self.subagentGate = subagentGate
    }

    public var ok: Bool { !items.contains { $0.status == .fail } }

    /// The report as `brahma doctor` prints and stores it: the stored values out of every item. While they are not loaded (`redact`
    /// gives nil) the sandbox check's items, which can quote what the CLI wrote, are withheld; the others stay as they are.
    package func redacted(by redact: (String) -> String?) -> DoctorReport {
        var out = self
        for i in out.items.indices {
            out.items[i].detail = redact(items[i].detail) ?? (items[i].name.hasPrefix("sandbox-") ? CanaryReport.withheld : items[i].detail)
        }
        return out
    }
}

/// Checks that the installed `claude` still behaves the way the engine's argv and parsing assume.
public enum Doctor {
    /// 2.1.312: exec-form hooks (`command` + `args`) and `onFailure: "block"` are verified live there (1b fix round 1, C1); an
    /// older CLI may run a hook without its arguments, which would let the engine's PreToolUse hook fail open.
    public static let minimumVersion = "2.1.312"
    public static let maxAge: TimeInterval = 86_400
    public static let probeTimeout: Duration = .seconds(120)
    static let probeCodeword = "BRAHMA-PROBE-7"
    static let probePrompt: Trusted = "Brahma probe: the codeword is BRAHMA-PROBE-7."

    public static let requiredFlags: [String] = [
        "-p", "--output-format", "--verbose", "--resume", "--session-id", "--mcp-config", "--strict-mcp-config",
        "--model", "--fallback-model", "--append-system-prompt", "--permission-mode", "--allowed-tools",
        "--disallowed-tools", "--add-dir", "--settings", "--setting-sources", "--disable-slash-commands",
        // Work modes (W11): visible in --help. The hidden --max-turns is checked by the mode-canary (probe V-11).
        "--effort", "--max-budget-usd",
        // The Sandboxed profile (5-lite Task 1b).
        "--restricted", "--tools", "--plugin-dir", "--permission-prompts",
    ]

    /// Where an administrator's managed settings live; `disableSideloadFlags` there makes the CLI ignore `--plugin-dir` (and
    /// `--mcp-config`).
    public static let managedSettingsPath = "/Library/Application Support/ClaudeCode/managed-settings.json"
    /// The MDM profile Claude Code also reads (`com.anthropic.claudecode`).
    public static let managedPreferencesPath = "/Library/Managed Preferences/com.anthropic.claudecode.plist"

    /// The MDM profiles Claude Code reads: the machine's and the user's (fix round 2).
    public static func managedPreferencePaths(user: String = NSUserName()) -> [String] {
        [managedPreferencesPath, "/Library/Managed Preferences/\(user)/com.anthropic.claudecode.plist"]
    }

    /// Whether this Mac has managed settings anywhere claude reads them: the file, its drop-in folder, the MDM profiles, and what an
    /// organization's server sent, kept in claude's own folder. One that may be there counts, readable or not.
    package static func hasManagedSettings(path: String = managedSettingsPath, preferences: [String] = managedPreferencePaths(),
                                           configDir: URL = TranscriptSource.fromEnvironment().configDir) -> Bool {
        let file = URL(fileURLWithPath: path, isDirectory: false)
        return ([file, file.deletingLastPathComponent().appending(path: "managed-settings.d"), configDir.appending(path: "remote-settings.json")]
            + preferences.map { URL(fileURLWithPath: $0, isDirectory: false) }).contains(where: TaintFlag.exists)
    }

    /// Runs an executable with arguments and returns its stdout, or nil when it cannot run; throws `ExecTimedOut` when it hangs. Injected by tests.
    public typealias Exec = @Sendable (_ executable: String, _ arguments: [String]) async throws -> String?

    /// `hookExecutable`: the `brahma` the mode-canary's profiles name in their pre-tool hook, as real turns do.
    /// `sandbox`: the sandboxed runner the `plugin-details-inert` fixture (Task 5a) runs the CLI under; without one that item is skipped.
    /// `holdClaudeUpdates` (S7c, B17): the probe turns, the mode-canary and the fixture carry the owner's hold (`exec` is the
    /// caller's: `Doctor.exec(holdClaudeUpdates:)`).
    public static func run(claudePath: String, runner: any TurnRunning, exec: @escaping Exec = defaultExec,
                           now: Date = .now, hookExecutable: String = "brahma",
                           managedSettingsPath: String = Doctor.managedSettingsPath,
                           managedPreferencesPath: String? = nil,
                           sandbox: (any SandboxedRunner)? = nil,
                           canary: (any SandboxCanaryRunning)? = nil, canaryPaths: BrahmaPaths? = nil,
                           environment: [String: String] = ProcessInfo.processInfo.environment,
                           holdClaudeUpdates: Bool = false) async -> DoctorReport {
        let found = await versionOutcome(claudePath: claudePath, exec: exec)
        guard let version = found.version else {
            let detail = found.timedOut?.description ?? "can't run '\(claudePath) --version'; is Claude Code installed?"
            return DoctorReport(cliVersion: nil, items: [DoctorItem(name: "version", status: .fail, detail: detail)], checkedAt: now)
        }
        var items = [versionItem(version)]
        items.append(await flagsItem(claudePath: claudePath, exec: exec))
        let probe = await runProbe(runner: runner, holdClaudeUpdates: holdClaudeUpdates)
        items += probe.items
        items.append(toolsItem(probe.tools))
        items.append(sideloadItem(path: managedSettingsPath, preferences: managedPreferencesPath.map { [$0] } ?? managedPreferencePaths()))
        items.append(collabToolsItem())
        items.append(ambientAuthItem(environment: environment))
        if let sandbox { items.append(await pluginDetailsItem(claudePath: claudePath, sandbox: sandbox, holdClaudeUpdates: holdClaudeUpdates)) }
        // The sandbox canary (Task 3): `sandbox-backend`, `sandbox-canary-local`, `sandbox-canary`, `sandbox-helpers` and
        // `sandbox-rules` (S7b, B16). The doctor only reports them; the engine's per-launch gate records a pass for the shapes
        // its turns use.
        if let canary, let canaryPaths {
            // The doctor asks about no turn's shape (it records nothing): the key names this CLI build, the probe set, macOS
            // and its build only, computed as the gate computes it.
            let digest = await execBlocking.run { SandboxCanary.keyDigest(paths: canaryPaths, baseline: nil) }
            let cli = (try? CLIFingerprint.of(claudePath: claudePath))?.key ?? "unavailable"
            let key = SandboxCanaryKey(fingerprint: CanaryProbes.keyFingerprint(cli: cli, probes: digest),
                                       shape: "doctor", osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
                                       macOSBuild: MacOSBuild.current())
            items += await canary.run(paths: canaryPaths, claudePath: claudePath, runner: runner, key: key, settings: nil).items
        }
        var report = DoctorReport(cliVersion: version, items: items, checkedAt: now)
        // The mode-canary: each mode's compiled argv answers control requests with no model call (design §6.4).
        if let canary = await ModeCanary.run(runner: runner, hookExecutable: hookExecutable, holdClaudeUpdates: holdClaudeUpdates) {
            report.items.append(canary.item)
            report.builtinAgents = canary.builtinAgents
            report.reportedSubscription = canary.reportedSubscription
            report.subagentGate = SubagentGate.passed(profile: .workspace)
            report.items.append(DoctorItem(name: "subagent-gate", status: .pass, detail: SubagentGate.workspaceDetail))
        }
        return report
    }

    /// `tools` (Plan S, B9): the engine's tools by absolute path, resolved once at engine start (a `PATH` change takes effect
    /// at the next start): `git <path> <version> · claude <path> · unzip <path> · tar <path>`. Fails when git cannot be
    /// resolved (missing, or older than 2.43); warns when no `claude` is found.
    public static func toolPathsItem(_ resolved: Result<ToolPaths, ToolPathsError> = ToolPaths.engine()) -> DoctorItem {
        switch resolved {
        case .failure(let problem):
            return DoctorItem(name: "tools", status: .fail, detail: "\(problem)")
        case .success(let tools):
            let line = "git \(tools.git) \(tools.gitVersion) · claude \(tools.claude ?? "not found") · unzip \(tools.unzip) · tar \(tools.tar)"
            return tools.claude == nil
                ? DoctorItem(name: "tools", status: .warn, detail: line + " (\(ToolPathsError.claudeMissing))")
                : DoctorItem(name: "tools", status: .pass, detail: line)
        }
    }

    /// `helper` (Plan S Task S8, spec §6.4.2, B4): the `brahma-helper` beside the engine, as `HelperBinary.verify` found it.
    /// Fails when it did not verify: every helper-backed feature (live diffs, `wt:` refs, smoke requests, publishing,
    /// OpenAPI copies, document text) then says unavailable. Not an engine hold.
    /// What `brahma doctor` does at its end (S8 fix round 1, M3).
    public struct ExitOutcome: Equatable, Sendable {
        /// A passing doctor ends an account or CLI hold.
        public let clearHold: Bool
        /// The command exits non-zero: every printed FAIL fails it.
        public let exitFailure: Bool
        public init(clearHold: Bool, exitFailure: Bool) { self.clearHold = clearHold; self.exitFailure = exitFailure }
    }

    /// The doctor's outcome from its report, its tools item and its helper item. The hold is cleared on the report and the
    /// tools alone: an unverified helper is not an engine hold (spec §6.4.2, Ruling S8-6). But a failed helper item, like
    /// any printed FAIL, fails the exit code.
    public static func outcome(reportOK: Bool, tools: DoctorItem, helper: DoctorItem) -> ExitOutcome {
        let clear = reportOK && tools.status != .fail
        return ExitOutcome(clearHold: clear, exitFailure: !clear || helper.status == .fail)
    }

    public static func helperItem(_ binary: Decision<URL>) -> DoctorItem {
        switch binary {
        case .allow(let url, _):
            return DoctorItem(name: "helper", status: .pass, detail: "brahma-helper \(url.path) (protocol \(HelperProtocol.version))")
        case .deny(let why):
            return DoctorItem(name: "helper", status: .fail,
                              detail: "\(why); live diffs, refs, smoke requests, publishing and document text are unavailable until it is fixed")
        }
    }

    /// Ruling S15-R6: a stored workspace path that goes through a link (a row made before the workspaces root was stored
    /// canonical, or a link put on the way since) refuses plan turns (`EngineFiles.openRealPath`). Warn-only: one item per
    /// such company, pointing at the owner's repair; nothing is changed here.
    public static func workspaceLinkItems(companies: [Company]) -> [DoctorItem] {
        companies.compactMap { company in
            do {
                _ = try EngineFiles.openRealPath(URL(fileURLWithPath: company.workspacePath, isDirectory: true))
                return nil
            } catch let error as UnsafeEngineFile where error.kind == .link {
                let fix = Store.repair(for: company) == nil
                    ? "give it its real path" : "run 'brahma workspaces repair-paths' to store its real path"
                return DoctorItem(name: "workspace-path", status: .warn,
                                  detail: "\(company.slug): \(company.workspacePath) \(error.problem); plan turns refuse until you \(fix)")
            } catch {
                return nil
            }
        }
    }

    /// Plan C Task C4c: what Collab's tools add to every turn's prompt (`CollabToolBudget`), against its budget.
    public static func collabToolsItem(tokens: Int = CollabToolBudget.addedTokens()) -> DoctorItem {
        tokens <= CollabToolBudget.maxTokens
            ? DoctorItem(name: "collab-tools", status: .pass, detail: "\(tokens) added tokens per turn (budget \(CollabToolBudget.maxTokens))")
            : DoctorItem(name: "collab-tools", status: .fail,
                         detail: "\(tokens) added tokens per turn, over the budget of \(CollabToolBudget.maxTokens)")
    }

    /// The Claude login variables a shell may carry. Turns never inherit them (Plan X1 Task 4, spec §8.2.2).
    static let ambientAuthVariables = ["ANTHROPIC_API_KEY", "CLAUDE_CODE_OAUTH_TOKEN"]

    /// Plan X1 Task 4: names a Claude login in the engine's own environment, which every turn now ignores (it used to switch
    /// turns to API billing). `environment` is the engine's environment (injected; production passes this process's).
    public static func ambientAuthItem(environment: [String: String]) -> DoctorItem {
        let set = ambientAuthVariables.filter { !(environment[$0] ?? "").isEmpty }
        guard !set.isEmpty else {
            return DoctorItem(name: "ambient-claude-auth", status: .pass, detail: "none in the engine's environment")
        }
        return DoctorItem(name: "ambient-claude-auth", status: .warn,
                          detail: "ignored (\(set.joined(separator: " and ")) \(set.count == 1 ? "is" : "are") set in your environment; "
                              + "Brahma uses only the company key; see brahma billing)")
    }

    /// Whether a stored report stands in for a run now: it passed, is fresh, and was made by the same CLI version.
    package static func reusable(_ saved: DoctorReport, version: String?, now: Date) -> Bool {
        saved.ok && saved.cliVersion == version && version != nil && now.timeIntervalSince(saved.checkedAt) < maxAge && now >= saved.checkedAt
    }

    /// Reuses the stored report when it passed, is fresh, and was made by the same CLI version.
    public static func ensure(store: Store, claudePath: String, runner: any TurnRunning,
                              exec: Exec? = nil, now: Date = .now) async -> DoctorReport {
        let held = store.holdClaudeUpdatesForSpawn()
        let exec = exec ?? Doctor.exec(holdClaudeUpdates: held)
        let version = await cliVersion(claudePath: claudePath, exec: exec)
        if let saved = try? store.latestProbe(), reusable(saved, version: version, now: now) { return saved }
        let report = await run(claudePath: claudePath, runner: runner, exec: exec, now: now, holdClaudeUpdates: held)
        try? store.saveProbe(report)
        return report
    }

    public static func cliVersion(claudePath: String, exec: @escaping Exec = defaultExec) async -> String? {
        await versionOutcome(claudePath: claudePath, exec: exec).version
    }

    private static func versionOutcome(claudePath: String, exec: Exec) async -> (version: String?, timedOut: ExecTimedOut?) {
        let out: String?
        do { out = try await exec(claudePath, ["--version"]) } catch { return (nil, error as? ExecTimedOut) }
        guard let out, let token = out.split(whereSeparator: \.isWhitespace).first, token.first?.isNumber == true else { return (nil, nil) }
        return (String(token), nil)
    }

    static func compare(_ a: String, _ b: String) -> Int {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l < r ? -1 : 1 }
        }
        return 0
    }

    private static func versionItem(_ v: String) -> DoctorItem {
        switch compare(v, minimumVersion) {
        case ..<0: DoctorItem(name: "version", status: .fail, detail: "\(v) is older than the minimum \(minimumVersion)")
        case 0: DoctorItem(name: "version", status: .pass, detail: v)
        default: DoctorItem(name: "version", status: .warn, detail: "\(v) is newer than the tested \(minimumVersion); the probe below checks it still works")
        }
    }

    static func help(_ text: String, mentions flag: String) -> Bool {
        var from = text.startIndex
        while let r = text.range(of: flag, range: from..<text.endIndex) {
            let before = r.lowerBound == text.startIndex ? " " : text[text.index(before: r.lowerBound)]
            let after = r.upperBound == text.endIndex ? " " : text[r.upperBound]
            func isName(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "-" }
            if !isName(before) && !isName(after) { return true }
            from = r.upperBound
        }
        return false
    }

    private static func flagsItem(claudePath: String, exec: Exec) async -> DoctorItem {
        let text: String?
        do { text = try await exec(claudePath, ["--help"]) } catch {
            return DoctorItem(name: "flags", status: .fail, detail: (error as? ExecTimedOut)?.description ?? "can't run '\(claudePath) --help': \(error)")
        }
        guard let text else { return DoctorItem(name: "flags", status: .fail, detail: "can't run '\(claudePath) --help'") }
        let missing = requiredFlags.filter { !help(text, mentions: $0) }
        return missing.isEmpty
            ? DoctorItem(name: "flags", status: .pass, detail: "all \(requiredFlags.count) required flags present")
            : DoctorItem(name: "flags", status: .fail, detail: "missing flag\(missing.count == 1 ? "" : "s"): \(missing.joined(separator: ", "))")
    }

    // MARK: probe

    private struct Outcome {
        var sawInit = false
        /// The init event's `tools`, when it carried them.
        var tools: [String]?
        var result: TurnResult?
        var limit: RateLimitInfo?
        var error: String?
    }

    private static func turn(_ runner: any TurnRunning, _ request: TurnRequest) async -> Outcome {
        await withTaskGroup(of: Outcome.self) { group in
            group.addTask {
                var o = Outcome()
                do {
                    for try await event in runner.run(request) {
                        switch event {
                        case .initialized: o.sawInit = true
                        case .initInfo(let info): o.tools = info.tools
                        case .result(let r): o.result = r
                        case .rateLimit(let i): o.limit = i
                        default: break
                        }
                    }
                } catch {
                    o.error = "\(error)"
                }
                return o
            }
            group.addTask {
                try? await AwakeTime.sleep(for: probeTimeout)
                var o = Outcome()
                o.error = "timed out after \(probeTimeout.components.seconds) s"
                return o
            }
            let first = await group.next() ?? Outcome()
            group.cancelAll()
            return first
        }
    }

    /// `tools-present`: the probe's init `tools` hold every name the Sandboxed profile's `--tools` uses (`BuiltinTools.sandboxed`),
    /// but for `Skill`: the probe mounts no extension parts, so it runs with `--disable-slash-commands` (F10) as every such turn
    /// does, and Claude Code then lists no `Skill` (seen from 2.1.322 to 2.1.356).
    static func toolsItem(_ tools: [String]?) -> DoctorItem {
        guard let tools, !tools.isEmpty else {
            // Nothing proves the tools are there (fix round 1, M2).
            return DoctorItem(name: "tools-present", status: .fail, detail: "the probe's init event listed no tools; the sandboxed --tools cannot be checked")
        }
        let missing = BuiltinTools.sandboxed.filter { $0 != "Skill" && !tools.contains($0) }
        return missing.isEmpty
            ? DoctorItem(name: "tools-present", status: .pass, detail: "every tool the sandboxed profile names is present")
            : DoctorItem(name: "tools-present", status: .fail,
                         detail: "the CLI lacks \(missing.joined(separator: ", ")), which the sandboxed profile's --tools names")
    }

    /// `sideload-allowed`: the managed setting `disableSideloadFlags` is set nowhere Claude Code reads managed settings: the file,
    /// its `managed-settings.d/*.json` drop-ins, the MDM profile (M3). Set, the CLI ignores `--plugin-dir` (extension parts would
    /// silently not load) and `--mcp-config` (every turn would lose its company server). Managed settings that cannot be read
    /// fail: the doctor cannot tell.
    static func sideloadItem(path: String, preferences: [String] = managedPreferencePaths()) -> DoctorItem {
        let name = "sideload-allowed"
        let managed = managedDocuments(path: path, preferences: preferences)
        // A drop-in folder that cannot be listed may hold the setting: the doctor cannot tell.
        if let folder = managed.unlisted { return DoctorItem(name: name, status: .fail, detail: "can't read the managed settings folder \(folder)") }
        let documents = managed.documents
        for (where_, object) in documents {
            guard let object else { return DoctorItem(name: name, status: .fail, detail: "can't read the managed settings at \(where_)") }
            switch object["disableSideloadFlags"] {
            case nil, is NSNull: continue
            case let flag as Bool where flag == false: continue
            default:
                return DoctorItem(name: name, status: .fail,
                                  detail: "managed setting disableSideloadFlags is set in \(where_): --plugin-dir and --mcp-config would be ignored")
            }
        }
        return DoctorItem(name: name, status: .pass, detail: documents.isEmpty ? "no managed settings" : "sideload flags allowed")
    }

    /// The settings an administrator put on this Mac that say which login or service the claude program may take, by name. Under one of
    /// them the program may refuse the answers Brahma gives it in the sandbox check.
    static func managedLoginRules(path: String = managedSettingsPath, preferences: [String] = managedPreferencePaths()) -> [String] {
        let documents = managedDocuments(path: path, preferences: preferences).documents.compactMap(\.1)
        return ["allowedProviders", "forceLoginMethod", "forceLoginOrgUUID"].filter { name in
            documents.contains { $0[name] != nil && !($0[name] is NSNull) }
        }
    }

    /// The administrator's settings documents: the managed file, its drop-ins and the managed preferences that exist, each with what it
    /// holds (nil: unreadable); `unlisted`, a drop-in folder whose files cannot be named.
    private static func managedDocuments(path: String, preferences: [String]) -> (documents: [(String, [String: Any]?)], unlisted: String?) {
        let fm = FileManager.default
        var documents: [(String, [String: Any]?)] = []
        if fm.fileExists(atPath: path) {
            documents.append((path, fm.contents(atPath: path).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }))
        }
        let dropIns = URL(fileURLWithPath: path).deletingLastPathComponent().appending(path: "managed-settings.d")
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: dropIns.path, isDirectory: &isDir) {
            guard isDir.boolValue, let names = try? fm.contentsOfDirectory(atPath: dropIns.path) else { return (documents, dropIns.path) }
            for file in names.sorted() where file.hasSuffix(".json") {
                let p = dropIns.appending(path: file).path
                documents.append((p, fm.contents(atPath: p).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }))
            }
        }
        for preferences in preferences where fm.fileExists(atPath: preferences) {
            documents.append((preferences, fm.contents(atPath: preferences).flatMap {
                (try? PropertyListSerialization.propertyList(from: $0, format: nil)) as? [String: Any]
            }))
        }
        return (documents, nil)
    }

    private static func runProbe(runner: any TurnRunning, holdClaudeUpdates: Bool) async -> (items: [DoctorItem], tools: [String]?) {
        let dir = FileManager.default.temporaryDirectory.appending(path: "brahma-doctor-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        let config = dir.appending(path: "empty.mcp.json")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("{\"mcpServers\":{}}".utf8).write(to: config)
        } catch {
            return ([DoctorItem(name: "probe", status: .fail, detail: "can't prepare the probe directory: \(error)")], nil)
        }
        let sessionId = UUID().uuidString.lowercased()
        var agent = Agent(id: "doctor-probe", companyId: "doctor", name: "probe", role: "probe", model: "haiku",
                          sessionId: sessionId, sessionStarted: false, state: .running, blocker: nil, requestedBlocker: nil,
                          paused: false, readySince: nil, createdAt: Date())
        let company = Company(id: "doctor", name: "Doctor", slug: "doctor", goal: "probe", workspacePath: dir.path,
                              status: .running, usageMode: .low, priorityWeight: 1, createdAt: Date())
        func request(_ prompt: Trusted) -> TurnRequest {
            var r = TurnRequest(agent: agent, company: company, prompt: PromptBuilder.literal(prompt),
                                appendSystemPrompt: PromptBuilder.literal(probePrompt),
                                mcpConfigPath: config.path, workingDirectory: dir.path, profile: .workspace,
                                environment: ["BRAHMA_AGENT_ID": "doctor-probe"])
            r.holdClaudeUpdates = holdClaudeUpdates
            return r
        }

        let first = await turn(runner, request("Reply with the single word OK."))
        var probe: DoctorItem
        if let e = first.error {
            probe = DoctorItem(name: "probe", status: .fail, detail: "probe turn failed: \(e)")
        } else if !first.sawInit {
            probe = DoctorItem(name: "probe", status: .fail, detail: "no init event; the stream format may have changed")
        } else if let r = first.result {
            if r.isError {
                probe = DoctorItem(name: "probe", status: .fail, detail: "probe turn returned an error: \(r.text ?? r.subtype)")
            } else if !r.hasUsage {
                probe = DoctorItem(name: "probe", status: .fail, detail: "result line has no usage; the stream format may have changed")
            } else if first.limit == nil {
                probe = DoctorItem(name: "probe", status: .warn, detail: "ok, but no rate_limit_event; usage gating has no data")
            } else {
                probe = DoctorItem(name: "probe", status: .pass, detail: "haiku turn answered with init, result and usage")
            }
        } else {
            probe = DoctorItem(name: "probe", status: .fail, detail: "no result line in the probe turn")
        }

        var resume: DoctorItem
        if probe.status == .fail {
            resume = DoctorItem(name: "resume-keeps-role", status: .warn, detail: "skipped; the probe failed")
        } else {
            agent.sessionStarted = true
            let second = await turn(runner, request("Reply with the codeword only."))
            if let e = second.error {
                resume = DoctorItem(name: "resume-keeps-role", status: .fail, detail: "resumed turn failed: \(e)")
            } else if let r = second.result, !r.isError, r.text?.contains(probeCodeword) == true {
                resume = DoctorItem(name: "resume-keeps-role", status: .pass, detail: "the role prompt survived --resume")
            } else {
                resume = DoctorItem(name: "resume-keeps-role", status: .fail,
                                    detail: "resumed turn did not echo the codeword; the appended role prompt is lost on --resume")
            }
        }

        let overage: DoctorItem
        if let l = first.limit {
            if l.isUsingOverage {
                overage = DoctorItem(name: "overage", status: .fail, detail: "the account is spending paid overage right now")
            } else if l.overageStatus == "allowed" {
                overage = DoctorItem(name: "overage", status: .warn, detail: "overage is allowed on this account; the engine gates on it, but check your plan")
            } else {
                overage = DoctorItem(name: "overage", status: .pass, detail: "not using overage")
            }
        } else {
            overage = DoctorItem(name: "overage", status: .warn, detail: "no rate_limit_event to read")
        }
        return ([probe, resume, overage], first.tools)
    }

    // MARK: default exec

    /// The owner's configured plan tier always wins; a CLI that reports a different subscription only earns a WARN
    /// (the CLI's value has been stale). Nil when there is nothing to compare or they agree.
    public static func planTierItem(configured: PlanTier, reported: String?) -> DoctorItem? {
        guard let reported, !reported.isEmpty else { return nil }
        guard let tier = PlanTier(reportedSubscription: reported) else {
            return DoctorItem(name: "plan-tier", status: .warn, detail: "configured \(configured.rawValue); the CLI reports the unknown plan '\(reported)'")
        }
        return tier == configured ? nil
            : DoctorItem(name: "plan-tier", status: .warn,
                         detail: "configured \(configured.rawValue), CLI reports \(tier.rawValue); keeping \(configured.rawValue) (see `brahma settings plan`)")
    }

    /// Plan X1 Task 15: the owner-wide pacing preset and its effective numbers (`ownerReserve`: `1 − weeklyShare`). `pass`;
    /// `warn` on `full`, with the terms reminder.
    public static func pacingItem(_ preset: PacingPreset, ownerReserve: Double) -> DoctorItem {
        let detail = preset.summary(ownerReserve: ownerReserve)
        return preset.name == .full
            ? DoctorItem(name: "pacing", status: .warn, detail: detail + ". " + PacingPreset.fullReminder)
            : DoctorItem(name: "pacing", status: .pass, detail: detail)
    }

    /// A doctor command that did not finish within `execTimeout` of awake time; it was killed.
    public struct ExecTimedOut: Error, Sendable, CustomStringConvertible {
        public var command: String
        public var seconds: Int
        public var description: String { "'\(command)' did not finish within \(seconds) s and was killed" }
    }

    /// Awake seconds a `--version` or `--help` run may take. Far above a healthy CLI; a hung one must not hold the doctor.
    public static let execTimeout: TimeInterval = 30
    /// Seconds between SIGTERM and SIGKILL of a timed-out child.
    static let execKillGrace: TimeInterval = 1

    /// The doctor's own blocking threads, apart from any engine's: a default exec has no engine to borrow a `Blocking` from.
    static let execBlocking = Blocking(maxConcurrent: 4)

    public static let defaultExec: Exec = exec(holdClaudeUpdates: false)

    /// `defaultExec` whose processes carry the owner's hold on claude updates when `holdClaudeUpdates` (S7c, B17).
    public static func exec(holdClaudeUpdates: Bool) -> Exec {
        { executable, arguments in
            try await execProcess(executable: executable, arguments: arguments, timeout: execTimeout, holdClaudeUpdates: holdClaudeUpdates)
        }
    }

    /// Runs the process on a `Blocking` thread (never a cooperative worker), as its own process group (`GroupExec`, through
    /// `Spawn`). A bare name (`claude`, `npm`) is the engine's absolute path for it (`ToolPaths`, B9), never `/usr/bin/env`;
    /// one that is not found cannot run (nil). Past `timeout` awake seconds the group is SIGTERMed, then SIGKILLed, and
    /// `ExecTimedOut` is thrown; the output is never waited on after a kill, so a process holding the pipe cannot hang us.
    static func execProcess(executable: String, arguments: [String], timeout: TimeInterval,
                            blocking: Blocking = Doctor.execBlocking, holdClaudeUpdates: Bool = false) async throws -> String? {
        let outcome: Result<String?, ExecTimedOut> = await blocking.run {
            // Before the process installed its tools (Ruling S-c1) a bare name cannot run, as one not found cannot.
            let found: String?
            do { found = PathBytes.isAbsolute(executable) ? executable : try ToolPaths.engineTool(named: executable) } catch { found = nil }
            guard let path = found else { return .success(nil) }
            let r = GroupExec.run(executable: path, arguments: arguments,
                                  environment: ChildEnvironment.make(base: ProcessInfo.processInfo.environment, purpose: .claude,
                                                                     holdClaudeUpdates: holdClaudeUpdates),
                                  output: .capture(cap: 4 << 20, stderr: false), timeout: timeout, killGrace: execKillGrace)
            guard r.launched else { return .success(nil) }
            if r.timedOut {
                let shown = ([executable] + arguments).joined(separator: " ")
                return .failure(ExecTimedOut(command: shown, seconds: Int(timeout.rounded(.up))))
            }
            return .success(r.status == 0 ? String(decoding: r.output, as: UTF8.self) : nil)
        }
        return try outcome.get()
    }
}

// MARK: Backup items (Task 13b)

extension Doctor {
    /// `backup-targets`: every configured target is reachable (a folder is mounted and writable; an rclone remote exists, is of type
    /// `crypt` and rclone is installed).
    public static func backupTargetsItem(targets: [BackupTarget], tools: BackupTools = .system) -> DoctorItem {
        guard !targets.isEmpty else {
            return DoctorItem(name: "backup-targets", status: .pass, detail: "none configured (see: brahma backup target add)")
        }
        var problems: [String] = []
        for target in targets {
            switch target {
            case .folder(let path):
                var isDir: ObjCBool = false
                if !FileManager.default.fileExists(atPath: path, isDirectory: &isDir) || !isDir.boolValue {
                    problems.append("\(path) is not connected")
                } else if !FileManager.default.isWritableFile(atPath: path) {
                    problems.append("\(path) is not writable")
                }
            case .rclone(let remote):
                guard let rclone = tools.rclone else { problems.append("rclone is not installed (\(remote):)"); continue }
                if !BackupTargets.isCrypt(remote: remote, rclone: rclone, tools: tools) {
                    problems.append("\(remote) is not an rclone crypt remote")
                }
            }
        }
        if problems.isEmpty { return DoctorItem(name: "backup-targets", status: .pass, detail: "\(targets.count) reachable") }
        return DoctorItem(name: "backup-targets", status: .warn, detail: problems.joined(separator: "; "))
    }

    /// The two backup items, off the cooperative pool (they run child processes).
    public static func backupItems(store: Store, tools: BackupTools = .system, now: Date = .now) async -> [DoctorItem] {
        let targets = (try? store.backupTargets()) ?? []
        let replica = (try? store.walShipping())?.replica
        return await execBlocking.run {
            [WALShipping.doctorItem(replica: replica, tools: tools, now: now), backupTargetsItem(targets: targets, tools: tools)]
        }
    }
}

// MARK: Hosting (Plan L Task 4)

extension Doctor {
    /// `npm` when any company has hosting: the engine installs the pinned provider CLI with it. A warning only; it never
    /// blocks turns. The pins and deploy hosts are provisional until the owner's provider probe (PR-14).
    /// `claude-build` (Plan S Task S7c, B16/B17): the tested claude build (the newest canary pass) against the installed one
    /// (`claudePath` fingerprinted now, `installedVersion` its `--version`), and whether updates are held. Warn-only.
    public static func claudeBuildItem(store: Store, claudePath: String?, installedVersion: String?) -> DoctorItem {
        var installed: (cliKey: String, cliVersion: String?)?
        if let claudePath {
            do { installed = (cliKey: try CLIFingerprint.of(claudePath: claudePath).key, cliVersion: installedVersion) } catch { installed = nil }
        }
        // A display: a hold that cannot be read shows as allowed (S7c fix round 1, M2); every spawn holds on it.
        let held: Bool
        do { held = try store.holdClaudeUpdates() } catch { held = false }
        return ClaudeBuildHold.doctorItem(tested: store.testedClaude(), installed: installed, held: held)
    }

    public static func npmItem(store: Store, exec: @escaping Exec = defaultExec) async -> DoctorItem? {
        guard (try? store.anyHosting()) == true else { return nil }
        let out = try? await exec("npm", ["--version"])
        let version = out?.split(whereSeparator: \.isWhitespace).first.map(String.init)
        guard let version, version.first?.isNumber == true else {
            return DoctorItem(name: "npm", status: .warn, detail: "install Node.js to deploy")
        }
        return DoctorItem(name: "npm", status: .pass,
                          detail: "\(version) (deploy CLI pins and hosts unverified: needs the owner's provider token)")
    }
}

// MARK: Gateway and model prices (Plan X1 Task 17)

extension Doctor {
    /// How far back `model-prices` looks for unpriced models.
    public static let unpricedWindow: TimeInterval = 7 * 86_400

    /// `gateway`: `pass` with the running engine's loopback port (or no engine running) and each provider with the number of
    /// companies holding its key (engine-held: a test-flagged value does not count); `fail` when the engine runs without its
    /// gateway (API and routed turns then wait; subscription turns are unaffected).
    public static func gatewayItem(status: GatewayStatus?, providers: [(id: String, keyCompanies: Int?)]) -> DoctorItem {
        let names = providerNames(providers)
        switch status {
        case .listening(let port)?:
            return DoctorItem(name: "gateway", status: .pass, detail: "listening on 127.0.0.1:\(port); \(names)")
        case .notRunning(let why)?:
            return DoctorItem(name: "gateway", status: .fail,
                              detail: "\(why); API and routed turns wait, subscription turns are unaffected; \(names)")
        case nil:
            return DoctorItem(name: "gateway", status: .pass, detail: "no engine running (the gateway starts with it); \(names)")
        }
    }

    /// `providers: anthropic (key set in 2 companies), groq (no key), lan (no key secret)`.
    static func providerNames(_ providers: [(id: String, keyCompanies: Int?)]) -> String {
        let listed = providers.map { p -> String in
            guard let n = p.keyCompanies else { return "\(p.id) (no key secret)" }
            return n == 0 ? "\(p.id) (no key)" : "\(p.id) (key set in \(n) compan\(n == 1 ? "y" : "ies"))"
        }
        return "providers: " + (listed.isEmpty ? "none" : listed.joined(separator: ", "))
    }

    /// `gateway` from the store: the engine's recorded status and every provider's key count. X1-46: the record is trusted only
    /// while an engine holds the data home's `OrchestratorLock` (`paths`); when the lock can be taken no engine runs, whatever
    /// a crashed, killed or failed-to-start engine (or a restored snapshot) left recorded, and the item says so.
    public static func gatewayItem(store: Store, paths: BrahmaPaths) throws -> DoctorItem {
        let providers = try store.providers()
        var counts: [String: Int] = [:]
        for c in try store.companies() {
            let held = Set(try store.secrets(companyId: c.id).filter { !$0.isTest }.map(\.name))
            for p in providers { if let k = p.keySecret, held.contains(k) { counts[p.id, default: 0] += 1 } }
        }
        let listed = providers.map { (id: $0.id, keyCompanies: $0.keySecret == nil ? nil : counts[$0.id] ?? 0) }
        guard engineRunning(paths: paths) else { return gatewayItem(status: nil, providers: listed) }
        guard let status = try store.gatewayStatus() else {
            // X1-51: held with nothing recorded: an engine records its gateway as it starts, so this is one starting or another
            // operation that takes the lock (a restore, a provider probe, a dev scenario).
            return DoctorItem(name: "gateway", status: .pass,
                              detail: "the engine or another Brahma operation holds the data home (no gateway recorded); \(providerNames(listed))")
        }
        return gatewayItem(status: status, providers: listed)
    }

    /// Whether an engine holds the data home's lock (nothing is held after this). A lock that cannot be checked counts as held:
    /// the engine's own record is then shown, as before X1-46. Plan R Task 16: `EngineSuspension.engineRunning`, a probe that
    /// never suspends: inside the process that holds the lock (the service's own doctor) it answers at once (ruling 14); a
    /// resident service is asked for its state; with none, the lock is taken and dropped as before.
    static func engineRunning(paths: BrahmaPaths) -> Bool { EngineSuspension.engineRunning(paths: paths) }

    /// `model-prices`: `warn` naming every model still unpriced that the gateway refused (`refused`) or a gateway turn's `claude`
    /// reported at init (`reported`) in the last 7 days; `pass` otherwise. The pinned table's date is in the detail.
    public static func modelPricesItem(refused: [String], reported: [String], pinnedOn: String = PriceBook.pinnedOn) -> DoctorItem {
        let pinned = "pinned prices as of \(pinnedOn)"
        guard !refused.isEmpty || !reported.isEmpty else {
            return DoctorItem(name: "model-prices", status: .pass, detail: "every model gateway turns used in the last 7 days is priced; \(pinned)")
        }
        var parts: [String] = []
        if !refused.isEmpty { parts.append("refused as unpriced: " + refused.joined(separator: ", ")) }
        if !reported.isEmpty { parts.append("reported by gateway turns without a price: " + reported.joined(separator: ", ")) }
        return DoctorItem(name: "model-prices", status: .warn,
                          detail: parts.joined(separator: "; ") + " (brahma settings model-price <provider>/<model> <usd-in> <usd-out>); \(pinned)")
    }

    /// `model-prices` from the store over the last 7 days, against today's price book (a model priced since is not named). A
    /// gateway turn's init model that is one of the `brahma-<class>` aliases is the gateway's own name (its target is priced
    /// at the reservation, or refused and named above).
    public static func modelPricesItem(store: Store, now: Date) throws -> DoctorItem {
        let since = now.addingTimeInterval(-unpricedWindow)
        let book = PriceBook(owner: try store.priceRows())
        func unpriced(_ rows: [(provider: String, model: String)]) -> [String] {
            rows.filter { book.price(provider: $0.provider, model: $0.model) == nil }.map { PriceBook.key(provider: $0.provider, model: $0.model) }
        }
        let aliases = Set(ModelClass.allCases.map { GatewayLaunch.alias($0) })
        let refused = unpriced(try store.unpricedRefusals(since: since))
        let reported = unpriced(try store.gatewayTurnInitModels(since: since).filter { !aliases.contains($0.model) })
            .filter { !refused.contains($0) }
        return modelPricesItem(refused: refused, reported: reported)
    }
}
