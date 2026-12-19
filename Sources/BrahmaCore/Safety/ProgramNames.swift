import Foundation
import BrahmaSafety

/// The programs a shell command starts, under whatever spelling: on a case-insensitive volume `CURL`, `/usr/bin/CURL` and a
/// spelling with a letter the volume reads as ASCII all run `curl` (`PathFold`), which `TaintPolicy.bashPatterns` does not see.
///
/// Only the word that names a program is folded, never the rest of the command: `git commit -m "Fix SSH key"`,
/// `grep -rn SSH Sources`, `python3 -E x.py` and a heredoc line that starts with "Git" start no network program, and folding the
/// whole text would taint them all. A word names a program when it stands first in a simple command (after assignments,
/// redirections and shell keywords), after a wrapper (`env`, `xargs`, `nice`, `xcrun`…) and its options, after `find -exec`, or
/// first in the text of `sh -c`, `eval` and `env -S`. Advisory like the patterns: the sandbox's network allowlist is the wall.
enum ProgramNames {
    private static let keywords: Set<String> = ["if", "then", "elif", "else", "while", "until", "do", "!", "coproc"]
    /// Wrappers the git classifier has no table for, with the options that take the next word.
    private static let moreWrappers: [String: [String: Bool]] = [
        "arch": [:], "xcrun": ["--sdk": true, "-sdk": true, "--toolchain": true, "-toolchain": true],
    ]

    /// Whether `command` starts a program of `TaintPolicy.bashPatterns` (or git, or a shell) by another spelling of its name.
    static func reachNetwork(_ command: String, depth: Int = 0) -> Bool {
        guard depth < 4 else { return true }   // as `GitClassifier.reachesNetwork`
        // (A CRLF is one Character, which the splitter would keep inside a word.)
        return GitClassifier.split(withoutHeredocs(command.replacingOccurrences(of: "\r\n", with: "\n"))).contains { starts($0, depth: depth) }
    }

    /// `command` with the letters beyond ASCII that the volume reads as ASCII ones replaced by them, every other character as
    /// it is; nil when there is none. Nothing ordinary spells a program with one, so the patterns read all of this text.
    static func foldedLookalikes(_ command: String) -> String? {
        guard !command.utf8.allSatisfy({ $0 < 0x80 }) else { return nil }
        var out = "", changed = false
        for u in command.unicodeScalars {
            let folded = u.isASCII ? "" : PathFold.fold(String(u))
            if !folded.isEmpty, folded.utf8.allSatisfy({ $0 < 0x80 }) { out += folded; changed = true } else { out.unicodeScalars.append(u) }
        }
        return changed ? out : nil
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    private static func starts(_ words: [GitClassifier.Word], depth: Int) -> Bool {
        var i = 0
        func rest(_ from: Int) -> String { from < words.count ? words[from...].map(\.text).joined(separator: " ") : "" }
        while i < words.count {
            let text = words[i].text
            if words[i].dynamic { return false }   // the git classifier's to judge (network but for a few inert programs)
            if keywords.contains(text) || matches(text, "^[A-Za-z_][A-Za-z0-9_]*\\+?=") { i += 1; continue }
            if matches(text, "^[0-9]*[<>]") { i += matches(text, "^[0-9]*[<>]+$") ? 2 : 1; continue }
            let spelled = GitClassifier.base(text), name = PathFold.fold(spelled)
            let isAlias = !PathBytes.equal(spelled, name)
            if let options = GitClassifier.wrapperOptions[name] ?? moreWrappers[name] {
                i += 1
                while i < words.count, words[i].text.hasPrefix("-"), !words[i].dynamic {
                    let option = words[i].text
                    if name == "env", option.hasPrefix("-S") || option.hasPrefix("--split-string") {
                        let value = option.hasPrefix("-S") ? String(option.dropFirst(2)) : PathBytes.dropping(option, prefix: "--split-string=") ?? ""
                        return reachNetwork(value + " " + rest(i + 1), depth: depth + 1)
                    }
                    i += options[option] == true ? 2 : 1
                }
                if name == "timeout", i < words.count, matches(words[i].text, "^[0-9.]+[smhd]?$") { i += 1 }
                continue
            }
            let line = name + (i + 1 < words.count ? " " + rest(i + 1) : "")
            if TaintPolicy.bashPatterns.contains(where: { line.range(of: $0, options: [.regularExpression, .anchored]) != nil }) { return true }
            // Git and a shell under another spelling: network, as `/usr/bin/git` and a shell with no literal text are.
            if name == "git" || name.hasPrefix("git-") { return isAlias }
            if GitClassifier.shells.contains(name) {
                guard let c = words[(i + 1)...].firstIndex(where: { matches($0.text, "^-[A-Za-z]*c[A-Za-z]*$") }), c + 1 < words.count else { return isAlias }
                return reachNetwork(words[c + 1].text, depth: depth + 1)
            }
            if text == "eval" { return reachNetwork(rest(i + 1), depth: depth + 1) }
            if name == "find" {
                return words.indices.contains { k in
                    k > i && ["-exec", "-execdir", "-ok", "-okdir"].contains(words[k].text) && starts(Array(words[(k + 1)...]), depth: depth)
                }
            }
            return false
        }
        return false
    }

    /// `command` without its comments and the bodies of its here-documents, which are text and not commands (a shell reading one
    /// is network by the git classifier). Left whole when it holds `((`, where `<<` is a shift.
    static func withoutHeredocs(_ command: String) -> String {
        guard command.contains("<<") || command.contains("#") else { return command }
        let chars = Array(command.unicodeScalars)
        var out = String.UnicodeScalarView(), pending: [(word: String, tabs: Bool)] = []
        var quote: Unicode.Scalar?, k = 0
        func at(_ i: Int) -> Unicode.Scalar? { i < chars.count ? chars[i] : nil }
        while k < chars.count {
            let ch = chars[k]
            if let q = quote {
                if ch == "\\", q == "\"", let next = at(k + 1) { out.append(ch); out.append(next); k += 2; continue }
                if ch == q { quote = nil }
                out.append(ch); k += 1; continue
            }
            switch ch {
            case "\\":
                out.append(ch); if let next = at(k + 1) { out.append(next) }
                k += 2
            case "'", "\"":
                quote = ch; out.append(ch); k += 1
            case "(" where at(k + 1) == "(":
                return command
            case "#" where k == 0 || " \t\n;&|()".unicodeScalars.contains(chars[k - 1]):
                while let c = at(k), c != "\n" { k += 1 }
            case "<" where at(k + 1) == "<" && at(k + 2) == "<":
                out.append(contentsOf: "<<<".unicodeScalars); k += 3
            case "<" where at(k + 1) == "<":
                out.append(contentsOf: "<<".unicodeScalars); k += 2
                let tabs = at(k) == "-"
                if tabs { out.append("-"); k += 1 }
                while let c = at(k), c == " " || c == "\t" { out.append(c); k += 1 }
                var word = String.UnicodeScalarView(), inner: Unicode.Scalar?
                while let c = at(k) {
                    if let q = inner { if c == q { inner = nil } else { word.append(c) } }
                    else if c == "'" || c == "\"" { inner = c }
                    else if c == "\\" { k += 1; out.append(c); if let next = at(k) { word.append(next); out.append(next) }; k += 1; continue }
                    else if " \t\n;&|()<>".unicodeScalars.contains(c) { break }
                    else { word.append(c) }
                    out.append(c); k += 1
                }
                pending.append((String(word), tabs))
            case "\n":
                out.append(ch); k += 1
                for doc in pending {
                    while k < chars.count {
                        var end = k
                        while end < chars.count, chars[end] != "\n" { end += 1 }
                        var line = chars[k..<end]
                        if doc.tabs { line = line.drop { $0 == "\t" } }
                        k = min(end + 1, chars.count)
                        if String(String.UnicodeScalarView(line)) == doc.word { break }
                    }
                }
                pending = []
            default:
                out.append(ch); k += 1
            }
        }
        return String(out)
    }
}
