import Foundation
import BrahmaSafety

/// The work one command may cost the classifier, counted in characters read (for a program name, what comparing it with the
/// patterns costs in such characters). Every text it reads (the command, then the text of
/// a `sh -c`, an `eval`, an `env -S` or a `find -exec` inside it) is charged before it is read; a command that spends more than
/// its allowance, which grows only with its length, counts as network. It runs in a hook and in the engine's event loop.
final class ClassifierMeter {
    static let stepsPerByte = 64
    /// One command's name against the patterns of `TaintPolicy.bashPatterns`, whatever its length.
    static let perCommand = 48
    /// One walk of the git pattern from a `git -` to the end of the text, per character: it costs more than reading one.
    static let perGitWalk = 4
    private(set) var steps = 0
    let limit: Int

    init(bytes: Int) { limit = max(1 << 20, bytes * Self.stepsPerByte) }

    var isSpent: Bool { steps > limit }
    /// Charges `n`; false when the allowance is spent.
    func spend(_ n: Int) -> Bool { steps += n; return !isSpent }
}

/// The programs a shell command starts, under whatever spelling: on a case-insensitive volume `CURL`, `/usr/bin/CURL` and a
/// spelling with a letter the volume reads as ASCII all run `curl` (`PathFold`), which `TaintPolicy.bashPatterns` does not see.
///
/// Only the word that names a program is folded, never the rest of the command: `git commit -m "Fix SSH key"`,
/// `grep -rn SSH Sources`, `python3 -E x.py` and a heredoc line that starts with "Git" start no network program, and folding the
/// whole text would taint them all. A word names a program when it stands first in a simple command (after assignments,
/// redirections and shell keywords), after a wrapper (`env`, `xargs`, `nice`, `xcrun`…) and its options, after `find -exec`, or
/// first in the text of `sh -c`, `eval`, `env -S` and `trap`. What it cannot tell (a wrapper's option it does not know, a program an
/// expansion names) is network. Not read: a command in the text another program runs (awk's `system()`, `osascript`).
/// Advisory like the patterns: the sandbox's network allowlist is the wall.
enum ProgramNames {
    typealias Word = GitClassifier.Word

    /// Shell words that stand before a command (`noglob`, `nocorrect` and `-` are zsh's).
    private static let keywords: Set<String> = ["if", "then", "elif", "else", "while", "until", "do", "!", "coproc", "noglob", "nocorrect", "-"]
    /// The wrappers' options (`true`: it takes the next word, or an attached value). The git classifier's own tables are shorter: it
    /// counts an option it does not list as network where a wrapper is the first word, and never sees one after `if` or a
    /// redirection, where `if ! command -v gh` and `then sudo -n true` are ordinary.
    private static let wrapperOptions: [String: [String: Bool]] = {
        func table(_ flags: String, values: String = "") -> [String: Bool] {
            Dictionary(uniqueKeysWithValues: flags.split(separator: " ").map { (String($0), false) } + values.split(separator: " ").map { (String($0), true) })
        }
        let sudo = table("-A -b -B -E -H -i -k -K -l -n -N -P -s -S -v", values: "-C -D -g -h -p -R -r -t -T -u -U")
        let xcrun = "find f run r verbose v log l no-cache n kill-cache k help h version show-sdk-path show-sdk-version show-sdk-build-version "
            + "show-sdk-platform-path show-sdk-platform-version show-toolchain-path"
        return [
            "nice": table("", values: "-n"), "env": table("-i -0 -v", values: "-u -C -P"), "sudo": sudo, "doas": table("-L -n -s", values: "-a -C -u"),
            "timeout": table("--foreground --preserve-status -v --verbose", values: "-s -k"),
            "xargs": table("-0 -o -p -r -t -x", values: "-a -d -E -I -J -L -n -P -R -s -S"),
            "stdbuf": table("", values: "-i -o -e"), "watch": table("-b -c -d -e -g -p -t -w -x", values: "-n"), "nohup": [:], "builtin": [:],
            "time": table("-a -h -l -p", values: "-o"), "command": table("-p"), "exec": table("-c -l", values: "-a"),
            "caffeinate": table("-d -i -m -s -u", values: "-t -w"), "script": table("-a -d -e -F -k -p -q -r", values: "-t -T"),
            "arch": table("-c -h -32 -64 -i386 -x86_64 -x86_64h -arm64 -arm64e", values: "-arch -d -e"),
            "xcrun": table(xcrun.split(separator: " ").map { "-\($0) --\($0)" }.joined(separator: " "), values: "-sdk --sdk -toolchain --toolchain"),
        ]
    }()
    private static let findLaunches: Set<String> = ["-exec", "-execdir", "-ok", "-okdir"]

    /// Whether `command` starts a program of `TaintPolicy.bashPatterns` (or git, or a shell) by another spelling of its name.
    static func reachNetwork(_ command: String, depth: Int = 0, meter: ClassifierMeter) -> Bool {
        guard depth < 4 else { return true }   // as `GitClassifier.reachesNetwork`
        // Read as bash and as zsh where they differ: zsh runs `{CURL x}` (a brace that touches a word opens a group as well), and
        // the `!` of its `>! out CURL x` belongs to the operator, where bash runs `>! CURL x` and writes to a file named `!`.
        let braces = command.utf8.contains(UInt8(ascii: "{")) ? [true, false] : [true], bangs = bangAfterOperator(command) ? [false, true] : [false]
        for braceWords in braces {
            for zshBang in bangs {
                guard meter.spend(command.utf8.count) else { return true }
                let read = commands(command, braceWords: braceWords, zshBang: zshBang, meter: meter)
                if read.contains(where: { starts($0, depth: depth, meter: meter) }) || meter.isSpent { return true }
            }
        }
        return false
    }

    /// Whether a `!` stands right after a `<`, `>`, `&` or `|`.
    private static func bangAfterOperator(_ command: String) -> Bool {
        var last: UInt8 = 0
        for byte in command.utf8 {
            if byte == UInt8(ascii: "!"), "<>&|".utf8.contains(last) { return true }
            last = byte
        }
        return false
    }

    /// The code points beyond ASCII that the volume reads as ASCII (`PathFoldTests` measures the list), and what they fold to.
    static let lookalikes: [Unicode.Scalar: String] = {
        let all: [Unicode.Scalar] = ["\u{DF}", "\u{17F}", "\u{37E}", "\u{1E9E}", "\u{1FEF}", "\u{212A}", "\u{FB00}", "\u{FB01}", "\u{FB02}",
                                     "\u{FB03}", "\u{FB04}", "\u{FB05}", "\u{FB06}"]
        return Dictionary(uniqueKeysWithValues: all.map { ($0, PathFold.fold(String($0))) })
    }()

    /// `command` with the letters beyond ASCII that the volume reads as ASCII ones replaced by them, every other character as
    /// it is; nil when there is none. Nothing ordinary spells a program with one, so the patterns read all of this text.
    static func foldedLookalikes(_ command: String) -> String? {
        guard !command.utf8.allSatisfy({ $0 < 0x80 }), command.unicodeScalars.contains(where: { lookalikes[$0] != nil }) else { return nil }
        var out = ""
        for u in command.unicodeScalars { if let ascii = lookalikes[u] { out += ascii } else { out.unicodeScalars.append(u) } }
        return out
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    private static func starts(_ words: [Word], depth: Int, meter: ClassifierMeter) -> Bool {
        guard depth < 4, meter.spend(words.reduce(words.count + ClassifierMeter.perCommand) { $0 + $1.text.utf8.count }) else { return true }
        var i = 0
        func rest(_ from: Int) -> String { from < words.count ? words[from...].map(\.text).joined(separator: " ") : "" }
        while i < words.count {
            let text = words[i].text
            if keywords.contains(text) || matches(text, "^[A-Za-z_][A-Za-z0-9_]*\\+?=") { i += 1; continue }
            if text == "repeat" { i += 2; continue }   // zsh: `repeat 3 CURL x`
            // An expansion names the program; a name this long is no file's.
            if words[i].dynamic || text.utf8.count > 1024 { return true }
            // (zsh: `=CURL` is the path of `CURL`.)
            let spelled = GitClassifier.base(text.hasPrefix("=") ? String(text.dropFirst()) : text), name = PathFold.fold(spelled)
            let isAlias = !PathBytes.equal(spelled, name)
            if name == "parallel" { return true }
            if let options = wrapperOptions[name] {
                i += 1
                while i < words.count, words[i].text.hasPrefix("-") {
                    let option = words[i].text
                    if words[i].dynamic { return true }
                    // A lone `-` is `env`'s `-i`, and no program; to `script` it is the file.
                    if option == "-" { if name == "script" { break }; i += 1; continue }
                    if option == "--" { i += 1; break }
                    if name == "env", option.hasPrefix("-S") || option == "--split-string" || option.hasPrefix("--split-string=") {
                        // Its text is split into the words of another `env` line, options of `env` first.
                        let attached = PathBytes.dropping(option, prefix: "--split-string=") ?? (option.hasPrefix("-S") ? String(option.dropFirst(2)) : "")
                        // Its escapes, comments and `${NAME}` are not a shell's.
                        let text = attached + " " + rest(i + 1)
                        if text.utf8.contains(where: { "\\#$".utf8.contains($0) }) { return true }
                        return reachNetwork("env " + text, depth: depth + 1, meter: meter)
                    }
                    // `command -v CURL` only looks it up.
                    if name == "command", matches(option, "^-p?[vV]$") { return false }
                    if let takesValue = options[option] { i += takesValue ? 2 : 1; continue }
                    // An attached value (`-n10`, `nice -5`) or flags in one word (`-0r`); of any other option it is not known whether
                    // it takes the next word.
                    guard !option.hasPrefix("--"), options[String(option.prefix(2))] == true || name == "nice" && matches(option, "^-[0-9]+$")
                            || option.utf8.count <= 16 && option.dropFirst().allSatisfy({ options["-\($0)"] == false }) else { return true }
                    i += 1
                }
                switch name {
                case "timeout":
                    guard i < words.count, matches(words[i].text, "^[0-9.]+[smhd]?$") else { return true }
                    i += 1
                case "script": i += 1   // the file it writes
                default: break
                }
                continue
            }
            let line = name + (i + 1 < words.count ? " " + rest(i + 1) : "")
            if TaintPolicy.bashPatterns.contains(where: { line.range(of: $0, options: [.regularExpression, .anchored]) != nil }) { return true }
            // Git and a shell under another spelling: network, as `/usr/bin/git` and a shell with no literal text are.
            if name == "git" || name.hasPrefix("git-") { return isAlias }
            if GitClassifier.shells.contains(name) {
                guard let c = words[(i + 1)...].firstIndex(where: { matches($0.text, "^-[A-Za-z]*c[A-Za-z]*$") }) else { return isAlias }
                // The text must be the very next word, literal, and not an option.
                guard c + 1 < words.count, !words[c + 1].dynamic, !words[c + 1].text.hasPrefix("-") else { return true }
                return reachNetwork(words[c + 1].text, depth: depth + 1, meter: meter)
            }
            if text == "eval" || text == "trap" {
                let from = i + 1 < words.count && words[i + 1].text == "--" ? i + 2 : i + 1
                // (`trap`'s text is its first word; the signals follow.)
                let code = text == "eval" ? rest(from) : from < words.count ? words[from].text : ""
                return reachNetwork(code, depth: depth + 1, meter: meter)
            }
            if name == "find" {
                // Each launched command, up to its `;` or `+`, once.
                var k = i + 1
                while k < words.count {
                    if findLaunches.contains(words[k].text) {
                        var end = k + 1
                        while end < words.count, words[end].text != ";", words[end].text != "+" { end += 1 }
                        if starts(Array(words[(k + 1)..<end]), depth: depth + 1, meter: meter) { return true }
                        k = end
                    }
                    k += 1
                }
            }
            return false
        }
        return false
    }

    /// `command` as simple commands, as a shell reads them: without comments, the bodies of its here-documents (text, not
    /// commands; a shell reading one is network by the git classifier) and its redirections with their targets. Read once, left
    /// to right, by Unicode scalar: a quote with a combining mark after it is a quote. `braceWords`: a brace that touches a word
    /// belongs to it (`{}`, and `{a,b}`, which an expansion makes into several words: `dynamic`); otherwise every brace
    /// separates commands. `zshBang`: a `!` right after a redirection's operator, or after `&`, is part of it. The caller charges `command` once for this; the here-documents' lines, compared with their delimiter,
    /// are charged here, and with the allowance spent the rest is not read.
    static func commands(_ command: String, braceWords: Bool, zshBang: Bool, meter: ClassifierMeter) -> [[Word]] {
        var chars: [Unicode.Scalar] = []
        chars.reserveCapacity(command.utf8.count)
        for u in command.unicodeScalars { if u == "\n", chars.last == "\r" { chars.removeLast() }; chars.append(u) }
        var commands: [[Word]] = [], words: [Word] = []
        var cur = "", dynamic = false, inWord = false, braces = 0
        var quote: Unicode.Scalar?, target = false   // `target`: the next word is a redirection's
        var pending: [(word: [Unicode.Scalar], tabs: Bool)] = []
        // Open parentheses since a `((`: an arithmetic `<<` there is a shift, and `#` a base.
        var arithmetic = 0
        var k = 0
        func at(_ i: Int) -> Unicode.Scalar? { i < chars.count ? chars[i] : nil }
        func add(_ u: Unicode.Scalar) { cur.unicodeScalars.append(u); inWord = true }
        func endWord() {
            if inWord { if target { target = false } else { words.append(Word(text: cur, dynamic: dynamic)) } }
            cur = ""; dynamic = false; inWord = false; braces = 0
        }
        func endCommand() { endWord(); target = false; if !words.isEmpty { commands.append(words) }; words = [] }

        /// The delimiter after `<<`, or `<<-`, at `k`.
        func readDelimiter() {
            let tabs = at(k) == "-"
            if tabs { k += 1 }
            while let c = at(k) {
                if c == " " || c == "\t" { k += 1 } else if c == "\\", at(k + 1) == "\n" { k += 2 } else { break }
            }
            var word: [Unicode.Scalar] = [], inner: Unicode.Scalar?
            while let c = at(k) {
                if let q = inner { if c == q { inner = nil } else { word.append(c) } }
                else if c == "'" || c == "\"" { inner = c }
                else if c == "\\" { k += 1; if let next = at(k), next != "\n" { word.append(next) } }
                else if " \t\n;&|()<>".unicodeScalars.contains(c) { break }
                else { word.append(c) }
                k += 1
            }
            pending.append((word, tabs))
        }
        /// The bodies of the pending here-documents, which start at `k`.
        func skipBodies() {
            for doc in pending {
                // A line continued by a backslash also counts with the next one, as far as it can still be the delimiter:
                // how many scalars the continued lines hold so far, and whether they are the start of the delimiter.
                var carried = 0, isPrefix = true
                while k < chars.count {
                    var end = k
                    while end < chars.count, chars[end] != "\n" { end += 1 }
                    guard meter.spend(end - k + 1) else { k = chars.count; break }
                    var line = chars[k..<end]
                    if doc.tabs { line = line.drop { $0 == "\t" } }
                    k = min(end + 1, chars.count)
                    if line.elementsEqual(doc.word) || carried > 0 && isPrefix && line.elementsEqual(doc.word[carried...]) { break }
                    if line.last == "\\", carried + line.count <= doc.word.count + 1 {
                        isPrefix = isPrefix && line.dropLast().elementsEqual(doc.word[carried..<(carried + line.count - 1)])
                        carried += line.count - 1
                        if carried == 0 { isPrefix = true }
                    } else { carried = 0; isPrefix = true }
                }
            }
            pending = []
        }

        while k < chars.count {
            let ch = chars[k]
            if let q = quote {
                if ch == q { quote = nil }
                else if q == "\"", ch == "\\", let next = at(k + 1) { k += 1; if next != "\n" { add(next) } }
                else { if q == "\"", ch == "$" || ch == "`" { dynamic = true }; add(ch) }
                k += 1; continue
            }
            k += 1
            switch ch {
            case "'", "\"": quote = ch; inWord = true
            case "\\":
                // (A backslash at the end of a line joins the two: whether a word stands here does not change.)
                if let next = at(k) { k += 1; if next != "\n" { add(next) } }
            case " ", "\t": endWord()
            case "\n": endCommand(); if !pending.isEmpty { skipBodies() }
            case "#" where !inWord && arithmetic == 0: while let c = at(k), c != "\n" { k += 1 }
            case "(":
                if arithmetic > 0 { arithmetic += 1 } else if at(k) == "(" { arithmetic = 2; k += 1 }
                endCommand()
            case ")": if arithmetic > 0 { arithmetic -= 1 }; endCommand()
            case "&" where at(k) == ">": endWord()   // `&>out`: the `>` is read next
            case ";", "&", "|":
                endCommand()
                if zshBang, ch == "&", at(k) == "!" { k += 1 }   // `&!` is `&|`: the job is let go of
            case "<", ">":
                // The descriptor before it (`2>`, `{fd}>`) is no word.
                if inWord, cur.utf8.allSatisfy({ (0x30...0x39).contains($0) }) || cur.hasPrefix("{") && cur.hasSuffix("}") { cur = ""; inWord = false }
                endWord()
                if at(k) == "(" { break }   // `<(…)`: the commands in it are read as any others
                if ch == "<", at(k) == "<", at(k + 1) != "<", arithmetic == 0 { k += 1; readDelimiter(); break }
                while let c = at(k), "<>&|".unicodeScalars.contains(c) { k += 1 }
                if zshBang, at(k) == "!" { k += 1 }
                target = true
            case "{" where !braceWords || !inWord && " \t\n".unicodeScalars.contains(at(k) ?? "\n"): endCommand()
            case "}" where !braceWords || !inWord: endCommand()
            case "{": braces += 1; add(ch)
            case "}": braces = max(0, braces - 1); add(ch)
            case "$", "`", "*", "?", "[": dynamic = true; add(ch)
            default:
                if braces > 0, ch == "," || ch == "." && at(k) == "." { dynamic = true }
                add(ch)
            }
        }
        if quote != nil { dynamic = true }   // an unclosed quote: the rest is one undeterminable word
        endCommand()
        return commands
    }
}
