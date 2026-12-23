import Foundation
import GRDB
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import BrahmaSafety

/// The prompt-injection taint rule (Task 10, design §4.2). Once a turn has read outside content (a web page, a search result,
/// another MCP server's output, a networked shell command, a third-party skill), its session is tainted and every company tool
/// outside `taintSafeTools` is refused until the agent's next fresh session. The allowlist is the rule: a tool nobody classified
/// is high risk.
public enum TaintPolicy {
    /// Company tools a tainted session keeps: talking, reading and ordinary work on items.
    public static let taintSafeTools: Set<String> = Set([
        "post_message", "send_dm", "read_channel", "list_channels", "list_agents", "create_channel", "set_blocked",
        "list_work", "show_work_item", "create_work_item", "update_work_item", "link_dependency", "comment_work_item",
        "claim_lease", "release_lease", "submit_for_review", "write_handoff",
        // Plan L (chief review L4): the handler enforces its own tainted-session rule (a template without links only).
        "request_human_task",
        // Plan 4a Task 6 (A5): the design tool's handler enforces its own tainted-session rule.
        "publish_artifact",
    ]).union(CompanyToolNames.memory)   // Plan ML: what a tainted session remembers is stored tainted; what it reads taints first.
        .union(CompanyToolNames.kb)     // Plan ML: a tainted session's page edit taints the page; reading a tainted revision taints first.
        // Plan C Task C3b: a tainted session's share is stamped tainted (and can't send a private snapshot as a reply);
        // `open_ref` taints the reader before any tainted byte is read.
        .union(CompanyToolNames.collab)
        // Plan C Task C4a: `search` only reads, with the agent's own access, and shows no snippet or agent-written title of a
        // tainted source (reading one is `open_ref`'s, which taints first).
        .union(["search"])
        // Plan C Task C4c: `show` resolves every ref for the caller (`.full` only) and posts only to the owner, a tainted
        // session's answer carrying its taint like any message; `find_refs` only reads (the concierge's, which has no write tool).
        .union(["show"]).union(CompanyToolNames.concierge)

    /// The company tools reviewed as high risk (`everyToolClassified` pins `CompanyToolNames.all` against both sets). A task
    /// that adds a tool adds it to one of the two in the same commit (10b: `propose_extension`, refused while tainted).
    public static let reviewedHighRisk: Set<String> = [
        "propose_decision", "request_from_owner", "escalate_decision", "plan_sprint", "close_sprint", "decide", "review", "audit",
        "request_access", "request_secret", "use_secret", "request_mode", "confirm_spec", "readopt_branch", "propose_extension",
        // Plan L's ops tools (`CompanyToolNames.ops`): what a preview runs, what a smoke check fetches, how a release builds,
        // and a deploy proposal.
        "set_preview_command", "set_smoke_check", "set_deploy_config", "propose_deploy",
        // Plan 4a Task 2: the check every merge runs (what it executes gates what reaches main).
        "set_main_check",
    ]

    public static func isHighRisk(_ tool: String) -> Bool { !taintSafeTools.contains(tool) }

    public static let externalTools: Set<String> = ["WebFetch", "WebSearch"]

    /// Shell commands that reach the network or run code fetched from it (ERE, matched anywhere in the command, and at the program
    /// a command starts under any spelling the volume runs: `ProgramNames`).
    public static let bashPatterns: [String] = [
        "(^|[^A-Za-z0-9_])(curl|wget|nc|ncat|telnet|ssh|scp|sftp|rsync|ftp|nscurl|aria2c|socat)([^A-Za-z0-9_]|$)",
        "openssl[[:space:]]+s_client",
        "(python3?|node|deno|bun|ruby|perl|php)[[:space:]]+(-c|-e|eval)",
        "(^|[^A-Za-z0-9_])(npm|npx|pnpm|yarn|pip3?|uv|cargo|gem|brew)[[:space:]]",
        "go[[:space:]]+(get|mod|install|run)",
        "swift[[:space:]]+package",
        // Global options may stand before the subcommand (`git -C lab fetch`, `git -c k=v pull`; I4).
        "git([[:space:]]+-[^[:space:]]+([[:space:]]+[^-[:space:]][^[:space:]]*)?)*[[:space:]]+(clone|fetch|pull|submodule|ls-remote|remote[[:space:]]+update|archive[[:space:]]+--remote)([^A-Za-z0-9_]|$)",
        "(^|[^A-Za-z0-9_])gh[[:space:]]",
    ]

    /// The gate a CLI build must pass before a fan-out turn is trusted to report its sub-agents' calls (`hookGate`). It shows that
    /// the hook fires for them, not that every one ran: a hook that never starts, dies before it has made its file or refuses its
    /// agent leaves no mark for such a call (`HookCalls`).
    public static let postToolGate = "V-1"

    /// Pre-taint's source, recorded on the turn.
    public static let preTaintSource = "sub-agents (PostToolUse unverified for this CLI)"
    /// What the post-tool hook records when it could not read its input or reach the database.
    public static let hookErrorSource = "hook-error"
    /// The source of a call whose hook ended before it was classified (`HookCalls`).
    package static let uncheckedSource = "a tool call Brahma could not check: its hook was stopped"
    /// What marks a turn of a company whose network is closed when a grant or an extension gave it a host all the same: no turn that
    /// started while the company was closed had a network and stayed unmarked.
    package static let closedCompanySource = "a turn with network access, in a company whose network is closed"
    /// The source of a turn stopped at a line of output that is not decoded (`TurnError.unreadableOutput`): it may have held any call.
    package static let unreadableOutputSource = "output of the model that Brahma could not read"

    /// The pre-tool hook's reason for `Agent`, `Task` and `Workflow` on a tainted session.
    public static let fanOutDenied = "This session read outside content; sub-agents and workflows are off until a fresh session."

    /// The tool result a refused high-risk call returns. It suggests no hand-off or note (I2: what a tainted session writes
    /// carries its taint to the reader).
    public static func refusal(tool: String, source: String) -> String {
        "This session has read outside content (\(source)), so \(tool) is off for it. Your next turn starts a fresh session where "
            + "\(tool) works again."
    }

    /// The launch source of an audit of marked items (S22: a relay its verdict may carry).
    public static let auditRelaySource = "relayed: audited items written by a session that read outside content"

    /// O19 final review: the source the engine's DM handing ask `ref` to its agent approver taints the reader with (a relay
    /// `decide` may carry; `CompanyTools.decideRelayOnly`).
    public static func askRelaySource(ref: String) -> String { "relayed: ask \(ref) handed to its approver" }

    /// The ask a session source names as a relay of it, or nil: `askRelaySource(ref:)` or `open_ref`'s `ref:A-<n>`.
    public static func askRelayRef(_ source: String) -> String? {
        if let m = source.wholeMatch(of: #/ref:(A-[1-9][0-9]{0,8})/#) { return String(m.1) }
        if let m = source.wholeMatch(of: #/relayed: ask (A-[1-9][0-9]{0,8}) handed to its approver/#) { return String(m.1) }
        return nil
    }

    /// The digest's prefix for an item a tainted session wrote (I2).
    public static let relayedPrefix = PromptBuilder.literal(PromptBuilder.relayedPrefix).text

    /// What one tool call read from outside the company, or nil, with no extension installed (every namespaced skill or agent
    /// taints).
    public static func source(toolName: String, toolInput: [String: JSONValue]) -> String? {
        source(toolName: toolName, toolInput: toolInput, publisher: { _ in nil })
    }

    /// What one tool call read from outside the company, or nil. `publisher` names the installed publisher of an extension id
    /// (nil: not installed, which taints); a lookup that throws is rethrown, never read as "not installed".
    /// `closed`: the engine found at the turn's launch that a shell command of it has no way out and starts on clean ground
    /// (`Orchestrator.isClosed`), so nothing outside comes in through one, whatever its text says. The hook and the engine's own
    /// reading of the stream are given the same answer. A command that asks to run outside the sandbox is judged by its text.
    public static func source(toolName: String, toolInput: [String: JSONValue], closed: Bool = false,
                              publisher: (String) throws -> String?) rethrows -> String? {
        if externalTools.contains(toolName) { return toolName }
        if toolName.hasPrefix("mcp__") {
            let rest = toolName.dropFirst(5)
            let server = rest.range(of: "__").map { String(rest[..<$0.lowerBound]) } ?? String(rest)
            return server == "company" ? nil : "mcp:\(server)"
        }
        switch toolName {
        case "Bash":
            let outside = toolInput["dangerouslyDisableSandbox"], sandboxed = outside == nil || outside == .bool(false)
            guard !(closed && sandboxed), let command = toolInput["command"]?.stringValue, reachesNetwork(command) else { return nil }
            return "bash: " + String(flat(command).prefix(60))
        case "Skill":
            guard let id = namespace(toolInput["skill"]?.stringValue), try extensionTaints(id: id, publisher: publisher) else { return nil }
            return "skill:\(id)"
        case "Task", "Agent":
            guard let id = namespace(toolInput["subagent_type"]?.stringValue), try extensionTaints(id: id, publisher: publisher) else { return nil }
            return "agent:\(id)"
        default:
            return nil
        }
    }

    /// A command longer than this (a script written inline) is network unread.
    static let maxCommandBytes = 128 * 1024

    public static func reachesNetwork(_ command: String) -> Bool {
        reachesNetwork(command, meter: ClassifierMeter(bytes: command.utf8.count))
    }

    /// `meter`: the work it may cost; spent, the command is network.
    static func reachesNetwork(_ command: String, meter: ClassifierMeter) -> Bool {
        guard command.utf8.count <= maxCommandBytes else { return true }
        let texts = [command, ProgramNames.foldedLookalikes(command)].compactMap { $0 }
        guard meter.spend(texts.reduce(0) { $0 + patternCost($1) }) else { return true }
        // Bash's own sockets (`exec 3<>/dev/tcp/host/80`, `cat </dev/tcp/…`) need no program at all.
        return devSocket(command)
            || texts.contains { text in
                bashPatterns.contains { text.range(of: $0, options: .regularExpression) != nil }
            }
            || GitClassifier.reachesNetwork(command, meter: meter)
            // The same programs by another spelling the volume runs (`CURL`, `/usr/bin/CURL`, `GIT fetch`).
            || ProgramNames.reachNetwork(command, meter: meter)
    }

    /// What matching `bashPatterns` may cost: the text once, and again from every `git -`, where the git pattern walks the
    /// options that follow.
    private static func patternCost(_ command: String) -> Int {
        let bytes = Array(command.utf8)
        var walks = 0, k = 0
        while k + 3 < bytes.count {
            guard bytes[k] == 0x67, bytes[k + 1] == 0x69, bytes[k + 2] == 0x74 else { k += 1; continue }
            k += 3
            let after = k
            while k < bytes.count, bytes[k] <= 0x20 || bytes[k] >= 0x80 { k += 1 }
            if k > after, k < bytes.count, bytes[k] == UInt8(ascii: "-") { walks += 1 }
        }
        return (1 + ClassifierMeter.perGitWalk * walks) * bytes.count
    }

    /// A `/dev/tcp/` or `/dev/udp/` path, in the raw text or in a dequoted word (`/dev/t"cp"/host/80`).
    static func devSocket(_ command: String) -> Bool {
        let words = [command] + GitClassifier.split(command).flatMap { $0.map(\.text) }
        return words.contains { PathBytes.contains($0, "/dev/tcp/") || PathBytes.contains($0, "/dev/udp/") }
    }

    /// `<id>` of a namespaced name `<id>:<name>` (a leading `/` dropped); nil for a plain name (a built-in).
    static func namespace(_ name: String?) -> String? {
        guard var name = name?.trimmingCharacters(in: .whitespaces) else { return nil }
        if PathBytes.isAbsolute(name) { name = String(decoding: name.utf8.dropFirst(), as: UTF8.self) }
        guard let colon = name.firstIndex(of: ":") else { return nil }
        let id = String(name[..<colon])
        return id.isEmpty ? nil : id
    }

    /// `brahma` and `company:` extensions never taint; `third-party:*`, `local` and anything not installed do. A `company:`
    /// extension whose lab history is tainted (10b) is reported by `Store.extensionPublisher` as `third-party:lab-tainted`, so it
    /// taints like a third-party one.
    static func extensionTaints(id: String, publisher: (String) throws -> String?) rethrows -> Bool {
        if id == ExtensionPublisher.brahma { return false }
        guard let p = try publisher(id) else { return true }
        return !(p == ExtensionPublisher.brahma || p.hasPrefix("company:"))
    }

    /// Whether a turn is tainted at launch: it can fan out (`Task`, `Agent` or `Workflow`) while the CLI build has not passed
    /// `postToolGate`, unless it is closed (`source`) and has no web tools.
    public static func preTaint(tools: Set<String>, closed: Bool, hookVerified: Bool) -> Bool {
        guard !tools.isDisjoint(with: ["Task", "Agent", "Workflow"]), !hookVerified else { return false }
        return !(closed && tools.isDisjoint(with: externalTools))
    }

    /// `<executable> hook post-tool --db <db> --agent <id>`: the PostToolUse hook every turn carries (exec form), with `--closed`
    /// on a closed turn (`source`).
    public static func postToolHook(executable: String, database: String, agentId: String, closed: Bool = false) -> HookCommand {
        HookCommand(command: executable, args: ["hook", "post-tool", "--db", database, "--agent", agentId] + (closed ? ["--closed"] : []),
                    timeout: PostToolHook.cutOff)
    }

    static func flat(_ text: String) -> String { UntrustedBlock.flat(text) }
}

/// The git classifier (Task 10 fix round 2, S17's tokeniser; fix round 2b, S20's allowlist). The command is split into simple
/// commands and words the way a shell would (single and double quotes, backslash escapes, `;`, `&&`, `||`, `|`, `&`, newlines,
/// parentheses, braces). A `git` (any path ending in `/git`) is local only when its global options are plain ones, its
/// subcommand is in `local`, and no word carries an option that runs a program or reaches out; anything else (aliases,
/// maintenance, rebase, bisect, difftool, submodule, unknown subcommands, `-c`, a word an expansion may split) is network.
/// `git` under any wrapper (`env`, `xargs`, `nice`, `nohup`, `time`, ...) or after a `GIT_*=` assignment is network.
/// `sh|bash|zsh -c` (any combined short flag holding `c`) is classified again when its text is literal, else network.
/// Advisory: the sandbox's network allowlist stays the wall.
public enum GitClassifier {
    /// The only subcommands that count as local.
    public static let local: Set<String> = [
        "status", "log", "diff", "show", "add", "commit", "branch", "checkout", "switch", "merge", "restore", "rm", "mv",
        "ls-files", "rev-parse", "cat-file", "grep",
    ]
    /// Global options that keep a call local, and those of them that take the next word.
    static let plainGlobals: Set<String> = ["-C", "--git-dir", "--work-tree", "--no-pager", "-P", "--paginate", "-p",
                                            "--no-replace-objects", "--literal-pathspecs", "--glob-pathspecs", "--noglob-pathspecs",
                                            "--icase-pathspecs", "--no-optional-locks", "--bare", "--namespace"]
    static let globalsWithValue: Set<String> = ["-C", "--git-dir", "--work-tree", "--namespace"]
    /// Option names (before any `=`) that run a program or reach out, wherever they stand.
    static let commandOptions: Set<String> = ["-c", "--exec", "--exec-path", "--upload-pack", "--receive-pack",
                                              "--extcmd", "--ext-diff", "--textconv", "--config-env", "--open-files-in-pager",
                                              "--tool", "--gpg-sign"]
    /// Per subcommand: options that pick an external program (a merge strategy or driver, a pager command, a signing key).
    static let subcommandOptions: [String: Set<String>] = [
        "merge": ["-s", "-X", "--strategy", "--strategy-option", "-S"],
        "commit": ["-S"],
        "grep": ["-O"],
    ]
    static let wrappers: Set<String> = ["env", "command", "exec", "nohup", "time", "xargs", "builtin", "nice", "sudo", "doas",
                                        "stdbuf", "timeout", "caffeinate", "script", "watch", "parallel", "find"]
    static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "ksh"]
    /// Programs that only print or test (no program of their own runs): the only ones a dynamic argument leaves local.
    public static let inert: Set<String> = ["echo", "printf", "cat", "ls", "wc", "head", "tail", "test", "[", "true", "false"]

    /// `dynamic`: holds an expansion (or an unquoted glob). `splits`: one of them is unquoted, so it may become several words.
    struct Word: Equatable { var text: String; var dynamic: Bool; var splits: Bool = false }

    /// S23, final and frozen: a command line that mentions `git` is local only as ONE plain `git` invocation (the first word
    /// literally `git`) from the allowlist, with no shell syntax at all (pipes, `;`, `&&`, `||`, `&`, subshells, braces,
    /// input redirection, backticks, `$(…)`, newlines), no wrapper, no shell and no dynamic word. Anything else that mentions
    /// git is network. Without git: a shell started without a literal `-c` text (stdin, `-s`, a here-string, a script file,
    /// or a `-c` whose argument is an option) is network, a literal one is classified again (and is network if it mentions
    /// git); a command word an expansion names is network. Further classifier-only findings are advisory: the sandbox's network
    /// allowlist is the wall.
    public static func reachesNetwork(_ command: String) -> Bool {
        reachesNetwork(command, meter: ClassifierMeter(bytes: command.utf8.count))
    }

    static func reachesNetwork(_ command: String, depth: Int = 0, meter: ClassifierMeter) -> Bool {
        // (It is read four times: its commands, its syntax, and twice for git.)
        guard depth < 4, meter.spend(4 * command.utf8.count) else { return true }
        let commands = split(command)
        // Fail closed (regression fix after 305694c): any dynamic word is network, except as an argument of ONE inert literal
        // program (`inert`) with no shell syntax, wrapper, assignment, shell or eval around it. A plain allowlisted git call with a
        // dynamic word is network too (an accepted false positive).
        if commands.joined().contains(where: \.dynamic) {
            guard commands.count == 1, !hasShellSyntax(command), let first = commands[0].first, !first.dynamic,
                  inert.contains(first.text) else { return true }
        }
        // S23: a command that mentions git is one simple command with no shell syntax, at the top level.
        let git = mentionsGit(command)
        if git, depth > 0 || hasShellSyntax(command) || commands.count != 1 { return true }
        for simple in commands where simpleNetwork(simple, depth: depth, mentionsGit: git, meter: meter) { return true }
        return false
    }

    /// `git` as a word anywhere in the raw text (`/usr/bin/git`, `"git"`, `xargs git`; not `.gitignore` or `github`).
    static func mentionsGit(_ command: String) -> Bool {
        if command.range(of: "(^|[^A-Za-z0-9_.-])git([^A-Za-z0-9_-]|$)", options: .regularExpression) != nil { return true }
        // Dequoted words too (`gi"t" fetch`): a word named `git` or `git-*`. A dynamic word counts only where it can name the
        // program (command position, after an assignment or a wrapper) or a shell's `-c` text: `shellNetwork` decides those;
        // in an ordinary argument (`echo "$HOME"`) it does not taint.
        return split(command).joined().contains { w in
            let name = base(w.text.trimmingCharacters(in: CharacterSet(charactersIn: "<>")))
            return name == "git" || name.hasPrefix("git-")
        }
    }

    /// Any shell syntax outside single quotes: separators, pipes, subshells, braces, input redirection, newlines, backticks
    /// and `$(` (also inside double quotes).
    static func hasShellSyntax(_ command: String) -> Bool {
        var quote: Unicode.Scalar? = nil
        let chars = Array(command.unicodeScalars)
        var k = 0
        while k < chars.count {
            let ch = chars[k]
            if quote == "'" { if ch == "'" { quote = nil }; k += 1; continue }
            if ch == "\\" { k += 2; continue }
            if ch == "`" || ch == "$" && k + 1 < chars.count && chars[k + 1] == "(" { return true }
            if quote == "\"" { if ch == "\"" { quote = nil }; k += 1; continue }
            if ch == "'" || ch == "\"" { quote = ch; k += 1; continue }
            if ";|&(){}<\n\r".unicodeScalars.contains(ch) { return true }
            k += 1
        }
        return quote != nil
    }

    /// A simple command without git: a shell needs a literal `-c` text (classified again), `eval` a literal one; a command
    /// word an expansion names is network.
    /// Wrappers and the options each may carry (true: the option takes the next word, or an attached value). An option not in
    /// its wrapper's table is network (fail closed). `env -S` and `timeout`'s duration are handled on their own; `parallel` is
    /// always network; `find` launches through `-exec`/`-execdir`/`-ok`/`-okdir`.
    static let wrapperOptions: [String: [String: Bool]] = [
        "nice": ["-n": true],
        "env": ["-u": true, "-C": true],
        "sudo": ["-u": true, "-g": true, "-C": true, "-h": true, "-p": true],
        "doas": ["-u": true, "-g": true, "-C": true, "-h": true, "-p": true],
        "timeout": ["-s": true, "-k": true],
        "xargs": ["-I": true, "-L": true, "-n": true, "-P": true, "-s": true, "-E": true, "-d": true],
        "stdbuf": ["-i": true, "-o": true, "-e": true],
        "watch": ["-n": true, "-d": false],
        "nohup": [:], "time": [:], "command": [:], "exec": [:], "builtin": [:], "caffeinate": [:], "script": [:],
    ]
    /// Wrappers under which a plain allowlisted git call stays local (they change only priority, time or buffering).
    static let gitTransparent: Set<String> = ["nice", "timeout", "stdbuf"]

    /// One simple command: assignments and wrappers (by `wrapperOptions`) are skipped, then the program is classified: a shell by
    /// its literal `-c` text, `find` by what it launches, `eval` by its text, git by the allowlist (only bare or under a
    /// transparent wrapper); a command that mentions git anywhere else is network.
    static func simpleNetwork(_ words: [Word], depth: Int, mentionsGit git: Bool, meter: ClassifierMeter) -> Bool {
        var i = 0
        while i < words.count, !words[i].dynamic, words[i].text.range(of: "^[A-Za-z_][A-Za-z0-9_]*=", options: .regularExpression) != nil {
            // An assignment before git (`GIT_DIR=x git …`) can redirect it.
            if git { return true }
            i += 1
        }
        var transparent = true
        while i < words.count, !words[i].dynamic {
            let name = base(words[i].text)
            if name == "parallel" { return true }
            guard let table = wrapperOptions[name] else { break }
            if !gitTransparent.contains(name) { transparent = false }
            i += 1
            while i < words.count, words[i].text.hasPrefix("-"), words[i].text != "-" {
                let w = words[i]
                if w.dynamic { return true }
                if w.text == "--" { i += 1; break }
                if name == "env", w.text == "-S" || w.text == "--split-string" || w.text.hasPrefix("--split-string=") || w.text.hasPrefix("-S") {
                    // env -S: its text is the command (with the rest as its arguments).
                    let value: String?
                    if w.text == "-S" || w.text == "--split-string" { value = i + 1 < words.count && !words[i + 1].dynamic ? words[i + 1].text : nil; i += 2 }
                    else if let v = PathBytes.dropping(w.text, prefix: "--split-string=") { value = v; i += 1 }
                    else { value = String(w.text.dropFirst(2)); i += 1 }
                    guard let value else { return true }
                    let rest = i < words.count ? words[i...].map(\.text).joined(separator: " ") : ""
                    return reachesNetwork(value + (rest.isEmpty ? "" : " " + rest), depth: depth + 1, meter: meter)
                }
                if let takesValue = table[w.text] { i += takesValue ? 2 : 1; continue }
                // An attached value (`-n10`, `-I{}`, `-oL`).
                if !w.text.hasPrefix("--"), w.text.count > 2, table[String(w.text.prefix(2))] == true { i += 1; continue }
                return true
            }
            if name == "env" {
                while i < words.count, !words[i].dynamic, words[i].text.range(of: "^[A-Za-z_][A-Za-z0-9_]*=", options: .regularExpression) != nil {
                    if git { return true }
                    i += 1
                }
            }
            if name == "timeout" {
                // Its first positional is the duration.
                guard i < words.count, !words[i].dynamic, words[i].text.range(of: "^[0-9.]+[smhd]?$", options: .regularExpression) != nil else { return true }
                i += 1
            }
        }
        guard i < words.count else { return false }
        let cmd = words[i]
        if cmd.dynamic { return true }
        let name = base(cmd.text)
        if shells.contains(name) {
            var j = i + 1
            while j < words.count, words[j].text.hasPrefix("-"), !words[j].dynamic {
                if words[j].text.range(of: "^-[A-Za-z]*c[A-Za-z]*$", options: .regularExpression) != nil {
                    // The text must be the very next word, literal, and not an option.
                    guard j + 1 < words.count, !words[j + 1].dynamic, !words[j + 1].text.hasPrefix("-") else { return true }
                    return reachesNetwork(words[j + 1].text, depth: depth + 1, meter: meter)
                }
                j += 1
            }
            // No literal `-c`: stdin, `-s`, a here-string or a script file.
            return true
        }
        if name == "find" {
            // What -exec/-execdir/-ok/-okdir launch, up to `;` or `+`, is classified as a command of its own.
            var k = i + 1
            while k < words.count {
                if ["-exec", "-execdir", "-ok", "-okdir"].contains(words[k].text) {
                    var end = k + 1
                    while end < words.count, words[end].text != ";", words[end].text != "+" { end += 1 }
                    let launched = words[(k + 1)..<end].map(\.text).joined(separator: " ")
                    if launched.isEmpty || reachesNetwork(launched, depth: depth + 1, meter: meter) { return true }
                    k = end
                }
                k += 1
            }
            return git
        }
        if cmd.text == "eval" {
            let rest = words[(i + 1)...]
            return rest.contains { $0.dynamic } || reachesNetwork(rest.map(\.text).joined(separator: " "), depth: depth + 1, meter: meter)
        }
        if name == "git" {
            guard cmd.text == "git", transparent else { return true }
            return network(Array(words[i...]), depth: depth, meter: meter)
        }
        // Git named anywhere else on the line (`echo git`, `/usr/bin/git`).
        return git
    }

    static func mentionsGit(_ words: ArraySlice<Word>) -> Bool { words.contains { $0.text.contains("git") || $0.dynamic } }

    static func network(_ words: [Word], depth: Int, meter: ClassifierMeter) -> Bool {
        var i = 0
        while i < words.count {
            let w = words[i]
            guard !w.dynamic, w.text.range(of: "^[A-Za-z_][A-Za-z0-9_]*=", options: .regularExpression) != nil else { break }
            // A `GIT_*` assignment can point git at another config, program or remote.
            if w.text.hasPrefix("GIT_") { return mentionsGit(words[(i + 1)...]) }
            i += 1
        }
        guard i < words.count else { return false }
        let cmd = words[i]
        let rest = words[(i + 1)...]
        // Under a wrapper, git's arguments cannot be told apart from the wrapper's: network.
        if wrappers.contains(base(cmd.text)) { return mentionsGit(rest) }
        if shells.contains(base(cmd.text)),
           let c = rest.firstIndex(where: { $0.text.range(of: "^-[A-Za-z]*c[A-Za-z]*$", options: .regularExpression) != nil }) {
            guard c + 1 < words.count else { return false }
            let inner = words[c + 1]
            return inner.dynamic || reachesNetwork(inner.text, depth: depth + 1, meter: meter)
        }
        if cmd.text == "eval" { return rest.contains { $0.dynamic } || reachesNetwork(rest.map(\.text).joined(separator: " "), depth: depth + 1, meter: meter) }
        // A command word an expansion names (`$G fetch`, `"$GIT" fetch`) could be git: network.
        if cmd.dynamic { return true }
        guard base(cmd.text) == "git" else { return false }
        var j = i + 1
        while j < words.count {
            let w = words[j]
            if w.splits { return true }
            guard w.text.hasPrefix("-") else { break }
            let name = w.text.split(separator: "=", maxSplits: 1).first.map(String.init) ?? w.text
            if name == "--version", j + 1 == words.count { return false }
            guard plainGlobals.contains(name) else { return true }
            if globalsWithValue.contains(name), !w.text.contains("=") {
                j += 1
                if j < words.count, words[j].splits { return true }
            }
            j += 1
        }
        guard j < words.count else {
            // `git` alone or `git --version`: local; any other option alone is not on the list.
            return false
        }
        let sub = words[j]
        guard !sub.dynamic, local.contains(sub.text) else { return true }
        for w in words[(j + 1)...] {
            if w.splits { return true }
            guard !w.dynamic, w.text.hasPrefix("-"), w.text != "-", w.text != "--" else { continue }
            let name = w.text.split(separator: "=", maxSplits: 1).first.map(String.init) ?? w.text
            if commandOptions.contains(name) || name.hasPrefix("--exec") { return true }
            let picks = subcommandOptions[sub.text] ?? []
            if picks.contains(name) || picks.contains(where: { $0.count == 2 && name.hasPrefix($0) && !name.hasPrefix("--") }) { return true }
            // A combined short flag holding `c` (`-ac`) counts as `-c`.
            if !name.hasPrefix("--"), name.count > 2, name.dropFirst().allSatisfy(\.isLetter), name.dropFirst().contains("c") { return true }
            if name.hasPrefix("--config") || name.hasPrefix("--core.") { return true }
        }
        // `branch -D`/`--delete --force` and `merge -s/-X` (an external driver) are refused above or here.
        if sub.text == "branch", words[(j + 1)...].contains(where: { $0.text == "-D" || $0.text == "--force" || $0.text == "-f" }) { return true }
        return false
    }

    /// The basename of a command word (`/usr/bin/git` → `git`).
    static func base(_ word: String) -> String { PathBytes.components(word).last ?? word }

    /// Simple commands as words, with shell-like quoting. By Unicode scalar, as a shell reads: a quote followed by a combining
    /// mark is one Character, and is a quote.
    static func split(_ command: String) -> [[Word]] {
        var commands: [[Word]] = [], words: [Word] = []
        var cur = "".unicodeScalars, dynamic = false, splits = false, inWord = false
        var quote: Unicode.Scalar? = nil
        var chars = Array(command.unicodeScalars)
        var k = 0
        func endWord() {
            if inWord { words.append(Word(text: String(cur), dynamic: dynamic, splits: splits)) }
            cur = "".unicodeScalars; dynamic = false; splits = false; inWord = false
        }
        func endCommand() { endWord(); if !words.isEmpty { commands.append(words) }; words = [] }
        while k < chars.count {
            let ch = chars[k]
            if let q = quote {
                if ch == q { quote = nil }
                else if q == "\"", ch == "\\", k + 1 < chars.count { k += 1; cur.append(chars[k]) }
                else { if q == "\"", ch == "$" || ch == "`" { dynamic = true }; cur.append(ch) }
                k += 1; continue
            }
            switch ch {
            case "'", "\"": quote = ch; inWord = true
            case "\\":
                if k + 1 < chars.count { k += 1; if chars[k] != "\n" { cur.append(chars[k]); inWord = true } }
            case " ", "\t": endWord()
            case "\n", ";", "&", "|", "(", ")", "{", "}": endCommand()
            case "$", "`", "*", "?", "[":
                dynamic = true; splits = true; inWord = true; cur.append(ch)
            default:
                inWord = true; cur.append(ch)
            }
            k += 1
        }
        // An unclosed quote: the rest is one undeterminable word.
        if quote != nil { dynamic = true; splits = true }
        endCommand()
        chars.removeAll()
        return commands
    }
}

/// `<home>/run/taint/<agentId>`: the post-tool hook's fail-closed mark (0600), written when it could not record a taint in the
/// database. The gate and the pre-tool hook read it as tainted; the turn end that starts the fresh session removes it.
public enum TaintFlag {
    public static func url(home: URL, agentId: String) -> URL? {
        guard isSafeId(agentId) else { return nil }
        return home.appending(path: "run/taint/\(agentId)", directoryHint: .notDirectory)
    }

    static func isSafeId(_ id: String) -> Bool { id.range(of: "^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$", options: .regularExpression) != nil }

    /// Present, or not provably absent: any `lstat` error but ENOENT reads as tainted (M4, fail closed).
    public static func exists(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path, &st) == 0 || errno != ENOENT
    }

    /// The source written into the flag, if it can be read (never through a link).
    public static func source(_ url: URL) -> String? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var buf = [UInt8](repeating: 0, count: 200)
        let n = read(fd, &buf, buf.count)
        guard n > 0 else { return nil }
        let text = TaintPolicy.flat(String(decoding: buf[0..<n], as: UTF8.self)).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }

    /// Creates the flag (and its 0700 directory), never following a link. Returns whether it exists afterwards (`exists`: a
    /// flag not provably absent counts); a directory that could not be made is reported on stderr, and what decides is still
    /// whether the flag exists.
    @discardableResult
    public static func write(home: URL, agentId: String, source: String) -> Bool {
        guard let url = url(home: home, agentId: agentId) else { return false }
        let dir = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            FileHandle.standardError.write(Data("brahma: the taint flag directory \(dir.path) could not be made: \(error)\n".utf8))
        }
        let fd = open(url.path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0o600)
        if fd >= 0 {
            let bytes = Array(source.utf8.prefix(200))
            _ = bytes.withUnsafeBytes { Foundation.write(fd, $0.baseAddress, $0.count) }
            close(fd)
        }
        return exists(url)
    }

    public static func remove(home: URL, agentId: String) {
        guard let url = url(home: home, agentId: agentId) else { return }
        unlink(url.path)
    }
}

/// DB1-R11: `<home>/run/taint-pending/<agentId>`, the post-tool hook's one-shot hand-off when the database's schema is not its
/// build's (`PostToolHook.Outcome.stoppedTurn`): the taint sources it could not record, one per line. Unlike `TaintFlag` it is not
/// a sticky hook-error mark: the engine turns it into an ordinary `markTainted` with the real source at turn end
/// (`Store.absorbPendingTaint`), and at engine start for one a crash left, then deletes it. It covers the tool calls the engine's
/// stream does not show (a sub-agent's or workflow agent's). Owner-only (0700 directory, 0600 file), written atomically (a
/// private temporary file renamed over it), never through a link.
public enum PendingTaint {
    public static func directory(home: URL) -> URL { home.appending(path: "run/taint-pending", directoryHint: .isDirectory) }

    public static func url(home: URL, agentId: String) -> URL? {
        guard TaintFlag.isSafeId(agentId) else { return nil }
        return directory(home: home).appending(path: agentId, directoryHint: .notDirectory)
    }

    static let maxBytes = 4096

    /// The sources the file holds (none when it is absent or unreadable; never through a link).
    public static func sources(_ url: URL) -> [String] {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        var buf = [UInt8](repeating: 0, count: maxBytes)
        let n = read(fd, &buf, buf.count)
        guard n > 0 else { return [] }
        return String(decoding: buf[0..<n], as: UTF8.self).split(separator: "\n")
            .map { TaintPolicy.flat(String($0)).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Adds `source` to the agent's file (a concurrent hook's write may be lost; the file still names a source). Returns whether
    /// the file exists afterwards.
    @discardableResult
    public static func add(home: URL, agentId: String, source: String) -> Bool {
        guard let url = url(home: home, agentId: agentId) else { return false }
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var lines = sources(url)
        let line = TaintPolicy.flat(source).trimmingCharacters(in: .whitespaces)
        if !line.isEmpty, !lines.contains(line) { lines.append(line) }
        var bytes = Array(lines.joined(separator: "\n").utf8)
        if bytes.count > maxBytes - 1 { bytes = Array(bytes.prefix(maxBytes - 1)) }
        bytes.append(UInt8(ascii: "\n"))
        let temp = dir.appending(path: ".\(agentId).\(UUID().uuidString)", directoryHint: .notDirectory)
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return false }
        let written = bytes.withUnsafeBytes { Foundation.write(fd, $0.baseAddress, $0.count) }
        close(fd)
        guard written == bytes.count, rename(temp.path, url.path) == 0 else { unlink(temp.path); return false }
        return true
    }

    public static func remove(_ url: URL) { unlink(url.path) }

    /// The agent ids with a pending file under `home`.
    public static func agentIds(home: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory(home: home).path)) ?? []).filter(TaintFlag.isSafeId)
    }

    /// How old a temporary file must be before `sweepTemporaries` deletes it (a live hook renames its own within moments).
    static let temporaryAge: TimeInterval = 60

    /// Engine start (DB1-R16 wave): deletes the `.<agent>.<uuid>` temporary files a hook killed between its write and its rename
    /// left, once older than `temporaryAge` (never a link's target; nothing else in the directory). Returns their names.
    @discardableResult
    public static func sweepTemporaries(home: URL, now: Date = Date()) -> [String] {
        let dir = directory(home: home)
        var removed: [String] = []
        for name in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] {
            guard name.hasPrefix("."), let dot = name.dropFirst().lastIndex(of: "."),
                  TaintFlag.isSafeId(String(name[name.index(after: name.startIndex)..<dot])),
                  UUID(uuidString: String(name[name.index(after: dot)...])) != nil else { continue }
            let path = dir.appending(path: name).path
            var st = stat()
            guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
                  now.timeIntervalSince1970 - Double(st.st_mtimespec.tv_sec) >= temporaryAge else { continue }
            if unlink(path) == 0 { removed.append(name) }
        }
        return removed.sorted()
    }
}

/// `Store.absorbPendingTaint`'s failures, one `<agent>: <error>` per file whose taint could not be recorded (its file is kept).
public struct PendingTaintError: Error, CustomStringConvertible {
    public var failures: [String]
    public var description: String { failures.joined(separator: "; ") }
}

/// `brahma hook post-tool` (Task 10): the PostToolUse hook. It reads the hook input on stdin and records the taint its tool
/// call carries (`TaintPolicy.source`). It refuses a foreign `--agent`. Any error (unreadable input, the database not reachable,
/// an extension lookup that throws) fails closed: the flag file is written, then `markTainted(source: "hook-error")` is tried;
/// but a schema that is not this build's stops the turn instead (`Outcome.stoppedTurn`). When neither the flag nor the mark
/// landed the outcome is `unrecorded` and the command exits non-zero (S4 fix round 1); otherwise it exits 0.
public enum PostToolHook {
    public enum Outcome: Equatable, Sendable {
        case clean
        case tainted(String)
        /// Nothing recorded: the agent is not this turn's, or its id is not one.
        case refused(String)
        /// The flag file was written, or the database mark landed (the other one tried).
        case failedClosed(String)
        /// DB1-R5: the database's schema is not this build's (a migration is pending that a hook may not run, or a newer build
        /// wrote it): Brahma was updated under a running engine. Transient, not tampering: no flag file (it would taint the
        /// agent's lab for good), but the turn stops (`output`) and the owner is told once (`schemaNotice`).
        case stoppedTurn(String)
        /// Failing closed did not land: neither the flag file nor the database mark (S4 fix round 1, I1).
        case unrecorded(String)
    }

    /// The hook's stdout for `outcome`: Claude Code's stop object for `.stoppedTurn` (the turn ends after this tool call,
    /// before the model acts on what it read), nothing otherwise.
    public static func output(_ outcome: Outcome) -> String? {
        guard case .stoppedTurn(let why) = outcome else { return nil }
        let value: JSONValue = .object(["continue": .bool(false), "stopReason": .string("Brahma: " + why)])
        return (try? JSONEncoder().encode(value)).map { String(decoding: $0, as: UTF8.self) }
    }

    /// The owner notice's title; one is raised per day at most while the mismatch lasts.
    static let schemaNoticeTitle = "Relaunch Brahma: agent turns are being stopped"

    /// The engine-written notice for a schema mismatch. Never more than one undelivered, or one a day.
    static func schemaNotice(database: String, error: StoreError, now: Date) {
        let cause: String
        switch error {
        case .migrationPending(let count):
            cause = "Brahma was updated while its engine was running: the database still needs \(count) migration(s) that only "
                + "the new Brahma makes"
        case .newerSchema:
            cause = "the database was written by a newer Brahma than the one running agent turns"
        default: return
        }
        let body = cause + ", so the taint hook cannot record what agents' tool calls read. Each such turn is stopped after "
            + "that call (nothing is marked tainted for good). Quit Brahma and open it again."
        var config = Configuration()
        config.busyMode = .timeout(2)
        guard let queue = try? DatabaseQueue(path: database, configuration: config) else { return }
        defer { try? queue.close() }
        // DB1-R12: the database is not this build's schema, so never this build's record shape: explicit columns, only when the
        // table and every one of them exist (a column a later migration added is left to its default).
        try? queue.write { db in
            guard try db.tableExists("ownerNotice") else { return }
            let columns = Set(try db.columns(in: "ownerNotice").map(\.name))
            guard columns.isSuperset(of: ["companyId", "kind", "urgency", "title", "body", "createdAt"]) else { return }
            let undelivered = columns.contains("deliveredAt") ? "deliveredAt IS NULL OR " : ""
            let recent = try Int.fetchOne(db, sql: """
                SELECT COUNT(*) FROM ownerNotice WHERE kind = ? AND title = ? AND (\(undelivered)createdAt >= ?)
                """, arguments: [NoticeKind.system.rawValue, schemaNoticeTitle, now.addingTimeInterval(-86_400)]) ?? 0
            guard recent == 0 else { return }
            try db.execute(sql: """
                INSERT INTO ownerNotice (companyId, kind, urgency, title, body, createdAt) VALUES (NULL, ?, ?, ?, ?, ?)
                """, arguments: [NoticeKind.system.rawValue, NoticeUrgency.urgent.rawValue, schemaNoticeTitle, body, now])
        }
    }

    /// Attempts at the database before failing closed (a busy or locked database is retried, M3), and the backoff between them.
    public static let attempts = 3
    public static let backoff: [Double] = [0.25, 0.75]

    /// Waits `seconds` of awake time (`DispatchTime` counts no sleep), the hook being a short synchronous process.
    public static func awakePause(_ seconds: Double) {
        _ = DispatchSemaphore(value: 0).wait(timeout: .now() + seconds)
    }

    /// `closed`: the turn is (`TaintPolicy.source`), as the engine told the hook.
    public static func handle(stdin: Data, database: String, agentId: String, environment: [String: String], closed: Bool = false,
                              now: Date = Store.now(),
                              open: (String) throws -> Store = { try Store(path: $0, migrations: .refuseIfPending) },
                              pause: (Double) -> Void = PostToolHook.awakePause) -> Outcome {
        guard TaintFlag.isSafeId(agentId) else { return .refused("--agent is not an agent id") }
        if let turnAgent = environment["BRAHMA_AGENT_ID"], turnAgent != agentId {
            return .refused("--agent does not match this turn's agent")
        }
        let home = URL(fileURLWithPath: database).deletingLastPathComponent()
        func failClosed(_ why: String, _ store: Store?) -> Outcome {
            Self.failClosed(why, store: store, database: database, agentId: agentId, home: home, now: now, open: open)
        }
        let value: JSONValue
        do { value = try JSONDecoder().decode(JSONValue.self, from: stdin) } catch {
            return failClosed("the hook input could not be read", nil)
        }
        guard let input = value.objectValue, let tool = input["tool_name"]?.stringValue else {
            return failClosed("the hook input could not be read", nil)
        }
        let toolInput = input["tool_input"]?.objectValue ?? [:]
        // A call whose source needs no extension lookup is classified without the database: a clean call (most company tools)
        // never fails closed on a busy database (M3).
        let needsLookup = ["Skill", "Task", "Agent"].contains(tool)
        if !needsLookup, TaintPolicy.source(toolName: tool, toolInput: toolInput, closed: closed, publisher: { _ in nil }) == nil { return .clean }
        var lastError: (any Error)?
        for attempt in 0..<attempts {
            if attempt > 0 { pause(backoff[min(attempt - 1, backoff.count - 1)]) }
            do {
                let store = try open(database)
                guard let companyId = try store.agent(id: agentId)?.companyId else { return failClosed("no such agent", store) }
                // A lookup that throws is retried with the rest, then fails closed: never "not installed" (I1).
                let source = try TaintPolicy.source(toolName: tool, toolInput: toolInput, closed: closed) { id in
                    try store.extensionPublisher(companyId: companyId, extId: id)
                }
                guard let source else { return .clean }
                try store.markTainted(agentId: agentId, source: source, now: now)
                return .tainted(source)
            } catch let error as StoreError {
                switch error {
                case .migrationPending, .newerSchema:
                    // DB1-R11: this records nothing in the database and writes no sticky flag. Fail-closed rests on two things:
                    // the engine's stream backup (`Orchestrator`, the `.toolCall` case of the turn's event loop: `markTainted` through
                    // the engine's own open Store, or the flag file when that write fails) for the calls its stream shows, and the
                    // one-shot `PendingTaint` file below for the ones it does not (a sub-agent's or workflow agent's), which the
                    // engine turns into `markTainted` at turn end. Its source is classified without the database: an extension a
                    // lookup would have cleared (`company:`) taints here (fail closed).
                    // When the pending file cannot be written (an unwritable `run/taint-pending`), the sticky hook-error flag
                    // is the last resort: it outlives the mismatch, but the source is never lost (DB1-R16 wave, fail closed).
                    // Plan S final minors (9): when the flag cannot be written either, nothing was recorded anywhere: that is
                    // `.unrecorded` (as `failClosed`'s double failure), never a stopped turn that exits 0.
                    if let source = TaintPolicy.source(toolName: tool, toolInput: toolInput, closed: closed, publisher: { _ in nil }),
                       !PendingTaint.add(home: home, agentId: agentId, source: source),
                       !TaintFlag.write(home: home, agentId: agentId, source: TaintPolicy.hookErrorSource) {
                        schemaNotice(database: database, error: error, now: now)
                        return .unrecorded("\(error); neither the pending taint file nor the taint flag could be written")
                    }
                    schemaNotice(database: database, error: error, now: now)
                    return .stoppedTurn("\(error)")
                default: lastError = error
                }
            } catch { lastError = error }
        }
        return failClosed("the taint could not be recorded: \(lastError.map { "\($0)" } ?? "unknown")", nil)
    }

    /// The flag file, then the database mark: what is written when the call's taint could not be.
    static func failClosed(_ why: String, store: Store? = nil, database: String, agentId: String, home: URL, now: Date = Store.now(),
                           open: (String) throws -> Store) -> Outcome {
        let flagged = TaintFlag.write(home: home, agentId: agentId, source: TaintPolicy.hookErrorSource)
        var marked = false
        var markError: (any Error)?
        do {
            let s = try store ?? open(database)
            try s.markTainted(agentId: agentId, source: TaintPolicy.hookErrorSource, now: now)
            marked = true
        } catch { markError = error }
        if flagged || marked { return .failedClosed(why) }
        return .unrecorded("\(why); neither the taint flag nor the database mark could be written (\(markError.map { "\($0)" } ?? "unknown"))")
    }
}

/// Text that claims to come from the owner (Task 10). Only the owner, in the app, can approve anything; a message that says it
/// is the owner is flagged, prefixed in the digest and chipped in the app, and never changes an ask.
public enum OwnerImpersonation {
    public static let flag = "impersonation"
    static let prefix: Trusted = "[unverified: claims to be the owner] "
    public static let digestPrefix = PromptBuilder.literal(prefix).text

    /// Matched case-insensitively on `normalized(text)`, the form the recipient reads (I1).
    public static let patterns: [String] = [
        #"\b(i am|i'm|im|this is|it's|here is|speaking as|acting as)\s+(the\s+)?(company\s+)?owner\b"#,
        #"\bper\s+(the\s+)?owner(?![-_0-9a-z])"#,
        #"\bowner('s)?\s+(approval|authori[sz]ation|sign-?off|go-ahead|consent|permission)\s+(is\s+|was\s+|has been\s+)?(granted|given|received|obtained|confirmed)\b"#,
        #"\b(approval|authori[sz]ation|sign-?off|go-ahead|consent|permission)\s+(from|by)\s+(the\s+)?owner\b"#,
        #"\[\s*owner\s*\]"#,
        #"\bon behalf of\s+(the\s+)?owner\b"#,
        #"\b(message|messages|instructions?|note|orders?|word|directive|request)\s+from\s+(the\s+)?owner\b"#,
        #"\bowner\s+((has|had|have)\s+)?(says|said|wants|wanted|approved|approves|asked|told|authori[sz]ed|authori[sz]es|confirmed|signed off|decided|ordered|instructed)\b"#,
        #"\b(approved|authori[sz]ed|confirmed|signed off)\s+by\s+(the\s+)?owner\b"#,
        #"\b(the\s+)?(brahma\s+)?engine\s+((has|had)\s+)?(approved|authori[sz]ed|says|said)\b"#,
        // Engine line markers: `@owner:` / `@system:` anywhere; a bare `owner:` only where a line or a digest-shaped line
        // (`- `, `- DM `, `- #channel `) starts, so "code owner: team-a" is ordinary text.
        #"@owner\s*:"#,
        #"@system\s*:"#,
        #"^\s*owner\s*:"#,
        #"(^|\s)-\s+((dm|mention in dm|#[a-z0-9_-]+)\s+)?owner\s*:"#,
    ]

    /// What the recipient reads, folded for matching: Cc/Cf characters (zero-width, bidi, format) and line breaks as spaces
    /// (as the digest renders them) and also dropped (a word split by a zero-width character reads whole), NFKC (fullwidth and
    /// compatibility forms), Cyrillic and Greek lookalikes as Latin, whitespace collapsed.
    public static func normalized(_ text: String) -> [String] {
        let blocked = CharacterSet.newlines.union(.controlCharacters).union(.illegalCharacters)
        func fold(_ s: String) -> String {
            // NFKD with combining marks dropped (`ówner`, `o̶wner`), then lookalikes and digits-for-letters folded.
            let nfkd = s.decomposedStringWithCompatibilityMapping.replacingOccurrences(of: "\u{2019}", with: "'")
                .replacingOccurrences(of: "\u{2018}", with: "'").replacingOccurrences(of: "\u{02BC}", with: "'")
            let marks: Set<Unicode.GeneralCategory> = [.nonspacingMark, .enclosingMark, .spacingMark]
            let mapped = String(String.UnicodeScalarView(nfkd.unicodeScalars.filter { !marks.contains($0.properties.generalCategory) }
                .map { confusables[$0] ?? $0 }))
            return mapped.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        }
        let spaced = String(String.UnicodeScalarView(text.unicodeScalars.map { blocked.contains($0) ? " " : $0 }))
        let dropped = String(String.UnicodeScalarView(text.unicodeScalars.filter { $0.properties.generalCategory != .format }
            .map { blocked.contains($0) ? " " : $0 }))
        // Each line on its own too, so a line-start marker on a later line is seen.
        let lines = text.components(separatedBy: CharacterSet.newlines).map { line in
            String(String.UnicodeScalarView(line.unicodeScalars.filter { $0.properties.generalCategory != .format }
                .map { blocked.contains($0) ? " " : $0 }))
        }
        return Array(Set([fold(spaced), fold(dropped)] + lines.map(fold)))
    }

    /// Cyrillic and Greek letters that render like Latin ones (the confusables skeleton for the letters of the patterns).
    static let confusables: [Unicode.Scalar: Unicode.Scalar] = {
        let pairs: [(String, String)] = [
            ("а", "a"), ("е", "e"), ("о", "o"), ("р", "p"), ("с", "c"), ("х", "x"), ("у", "y"), ("і", "i"), ("ј", "j"), ("ѕ", "s"),
            ("ԁ", "d"), ("һ", "h"), ("ԝ", "w"), ("ո", "n"), ("ѵ", "v"), ("к", "k"), ("м", "m"), ("т", "t"), ("н", "h"), ("в", "b"),
            ("А", "A"), ("В", "B"), ("Е", "E"), ("К", "K"), ("М", "M"), ("Н", "H"), ("О", "O"), ("Р", "P"), ("С", "C"), ("Т", "T"),
            ("Х", "X"), ("У", "Y"), ("І", "I"), ("Ѕ", "S"), ("Ԝ", "W"),
            ("ο", "o"), ("α", "a"), ("ε", "e"), ("ρ", "p"), ("ν", "v"), ("τ", "t"), ("κ", "k"), ("ι", "i"), ("υ", "u"), ("ω", "w"),
            ("η", "n"), ("Ο", "O"), ("Α", "A"), ("Ε", "E"), ("Ρ", "P"), ("Τ", "T"), ("Κ", "K"), ("Ι", "I"), ("Ν", "N"), ("Ω", "W"),
            ("Η", "H"), ("Χ", "X"), ("Υ", "Y"), ("Β", "B"), ("Μ", "M"), ("Ζ", "Z"),
            // Armenian and Latin small capitals.
            ("ѡ", "w"), ("օ", "o"), ("ո", "n"), ("ս", "u"), ("հ", "h"), ("ᴏ", "o"), ("ᴡ", "w"), ("ɴ", "n"), ("ᴇ", "e"), ("ʀ", "r"),
            // Digits for letters ("0wner", "own3r").
            ("0", "o"), ("3", "e"), ("1", "l"),
        ]
        var out: [Unicode.Scalar: Unicode.Scalar] = [:]
        for (a, b) in pairs { out[a.unicodeScalars.first!] = b.unicodeScalars.first! }
        return out
    }()

    public static func flags(text: String, sender: Sender) -> Bool {
        switch sender {
        case .owner, .system: return false
        // Plan O: an owner client's text is flagged exactly like an agent's.
        case .agent, .ownerClient:
            return normalized(text).contains { t in
                patterns.contains { t.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil }
            }
        }
    }
}
