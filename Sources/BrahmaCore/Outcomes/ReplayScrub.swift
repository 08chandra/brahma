import Foundation

/// What the scrub of one export knows (Plan O Task O8, spec §6.4.2). `gate` nil: the stored values could not be read, and
/// every line is withheld.
public struct ScrubContext: Sendable {
    public var gate: GlobalSearch.TextGate?
    public var dataHome: String
    public var workspaces: [String]
    public var home: String
    /// The owner's own names (the macOS full user name, the recorded git `user.name`): each becomes `owner`.
    public var ownerNames: [String]
    /// Host names kept as written (the production host of a release); every other host becomes `<host>`.
    public var keepHosts: Set<String>
    /// This Mac's names (`ProcessInfo.hostName`, the local host name, the computer name): each becomes `<this-mac>`.
    public var machineNames: [String]

    public init(gate: GlobalSearch.TextGate?, dataHome: String, workspaces: [String], home: String, ownerNames: [String],
                keepHosts: Set<String>, machineNames: [String] = []) {
        self.gate = gate; self.dataHome = dataHome; self.workspaces = workspaces; self.home = home
        self.ownerNames = ownerNames; self.keepHosts = keepHosts; self.machineNames = machineNames
    }

    /// This Mac's names (fix round: spec §6.4.2 step 4): the network host name (`ProcessInfo.hostName`) and its first label,
    /// the computer name (`Host.current().localizedName`, such as "Ann's MacBook Pro", with a straight and a curly apostrophe),
    /// and the local host name macOS derives from it (`Anns-MacBook-Pro`, and with `.local`). Read locally; nothing is looked up.
    public static func localMachineNames() -> [String] {
        machineNames(hostName: ProcessInfo.processInfo.hostName, computerName: Host.current().localizedName)
    }

    /// The forms `localMachineNames` scrubs, from the two names it reads (pure, for tests).
    public static func machineNames(hostName: String, computerName: String?) -> [String] {
        var names = [hostName]
        if let dot = hostName.firstIndex(of: ".") { names.append(String(hostName[..<dot])) }
        if let computer = computerName?.trimmingCharacters(in: .whitespaces), !computer.isEmpty {
            names.append(computer)
            names.append(computer.replacingOccurrences(of: "'", with: "\u{2019}"))
            names.append(computer.replacingOccurrences(of: "\u{2019}", with: "'"))
            // The local host name: letters, digits and hyphens (an apostrophe dropped, every other run a hyphen).
            var local = ""
            for ch in computer where !"'\u{2019}".contains(ch) {
                if ch.isASCII, ch.isLetter || ch.isNumber { local.append(ch) } else if local.last != "-" { local.append("-") }
            }
            local = local.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            if !local.isEmpty { names += [local, local + ".local"] }
        }
        var seen = Set<String>()
        return names.filter { !$0.isEmpty && $0 != "localhost" && seen.insert($0.lowercased()).inserted }
    }

    /// The owner's names (spec §6.4.2 step 4): the macOS full and short user names and git's `user.name`, global
    /// (`~/.gitconfig`, `~/.config/git/config`) and each company repository's own (`.git/config`). Names shorter than three
    /// characters are left out (they would match ordinary words).
    public static func ownerNames(home: String, workspaces: [String]) -> [String] {
        var names = [NSFullUserName(), NSUserName()]
        names += gitUserNames(home: home, workspaces: workspaces)
        var seen = Set<String>()
        return names.map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.count >= 3 && seen.insert($0.lowercased()).inserted }
    }

    /// How deep `[include]` and `[includeIf …]` files are followed (the file itself is depth 0).
    static let maxIncludeDepth = 3
    /// How many config files one export tries in all: the roots (always read), then what they include, until this many.
    static let maxConfigFiles = 32

    /// git's `user.name` from the global config files and each workspace's `.git/config`, and from the files they include
    /// (`include.path`, and every `includeIf.<condition>.path`, whatever the condition: more names only scrub more), at most
    /// `maxIncludeDepth` deep. Breadth first, so the roots are read before any include and one config's includes never keep
    /// another root from being read; past `maxConfigFiles` files no include is. Each file is read only when it is a regular
    /// file of this user's with a single link, opened without following a link (`EngineFiles.readNoFollow`: a root under the
    /// home or its workspace, an included one under its own folder), at most 256 KB; a file already tried is not read again.
    /// An include path is the git config's: `~/` the home, a relative path the including file's folder.
    public static func gitUserNames(home: String, workspaces: [String]) -> [String] {
        let homeURL = URL(fileURLWithPath: home)
        var queue: [(url: URL, root: URL, depth: Int)] = [".gitconfig", ".config/git/config"].map { (homeURL.appending(path: $0), homeURL, 0) }
        for w in workspaces where PathBytes.isAbsolute(w) {
            let root = URL(fileURLWithPath: w)
            queue.append((root.appending(path: ".git/config"), root, 0))
        }
        var out: [String] = []
        var tried = Set<String>()
        var next = 0
        while next < queue.count {
            let (url, root, depth) = queue[next]
            next += 1
            let file = url.standardizedFileURL
            guard depth == 0 || tried.count < maxConfigFiles, tried.insert(file.path).inserted,
                  let data = EngineFiles.readNoFollow(file, under: root, limit: 256 * 1024) else { continue }
            let parsed = gitConfigEntries(String(decoding: data, as: UTF8.self))
            out += parsed.names
            guard depth < maxIncludeDepth else { continue }
            // No more than could still be read (a 256 KB file can hold thousands of include lines).
            for path in parsed.includes.prefix(maxConfigFiles) where !path.isEmpty {
                let target: URL
                if PathBytes.equal(path, "~") {
                    target = homeURL
                } else if let rest = PathBytes.dropping(path, prefix: "~/") {
                    target = homeURL.appending(path: rest)
                } else if PathBytes.isAbsolute(path) {
                    target = URL(fileURLWithPath: path)
                } else {
                    target = file.deletingLastPathComponent().appending(path: path)
                }
                queue.append((target, target.standardizedFileURL.deletingLastPathComponent(), depth + 1))
            }
        }
        return out
    }

    /// Every `name = …` in a `[user]` section of a git config file (quotes removed; comments after `#` or `;` dropped).
    public static func gitConfigUserNames(_ text: String) -> [String] { gitConfigEntries(text).names }

    /// A git config file's `user.name` values and its `include.path` / `includeIf.….path` values. A section header may carry
    /// an entry on the same line (`[user] name = Ann`).
    static func gitConfigEntries(_ text: String) -> (names: [String], includes: [String]) {
        var names: [String] = [], includes: [String] = []
        var section = ""
        for raw in text.split(whereSeparator: \.isNewline) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                guard let close = line.firstIndex(of: "]") else { continue }
                let header = line[line.index(after: line.startIndex)..<close].trimmingCharacters(in: .whitespaces)
                // `[user]`, `[include]`, `[includeIf "gitdir:~/w/"]`: the section's name, before any subsection.
                section = String(header.prefix { !$0.isWhitespace && $0 != "\"" && $0 != "." }).lowercased()
                line = line[line.index(after: close)...].trimmingCharacters(in: .whitespaces)
                if line.isEmpty { continue }
            }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            var value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\""), let close = value.dropFirst().firstIndex(of: "\"") {
                value = String(value[value.index(after: value.startIndex)..<close])
            } else if let comment = value.firstIndex(where: { $0 == "#" || $0 == ";" }) {
                value = value[..<comment].trimmingCharacters(in: .whitespaces)
            }
            guard !value.isEmpty else { continue }
            if section == "user", key == "name" { names.append(value) }
            if section == "include" || section == "includeif", key == "path" { includes.append(value) }
        }
        return (names, includes)
    }
}

/// How many times each rule changed a line. Counts only, never a removed value.
public struct ScrubCounts: Codable, Equatable, Sendable {
    public var tainted = 0, withheld = 0, paths = 0, emails = 0, phones = 0, ips = 0, macs = 0, urls = 0, names = 0, hidden = 0
    /// Host names (this Mac's, `*.local`, bare host names): added in review (§16 item 8).
    public var hosts = 0

    public init(tainted: Int = 0, withheld: Int = 0, paths: Int = 0, emails: Int = 0, phones: Int = 0, ips: Int = 0, macs: Int = 0,
                urls: Int = 0, names: Int = 0, hidden: Int = 0, hosts: Int = 0) {
        self.tainted = tainted; self.withheld = withheld; self.paths = paths; self.emails = emails; self.phones = phones
        self.ips = ips; self.macs = macs; self.urls = urls; self.names = names; self.hidden = hidden; self.hosts = hosts
    }

    public static func + (a: ScrubCounts, b: ScrubCounts) -> ScrubCounts {
        ScrubCounts(tainted: a.tainted + b.tainted, withheld: a.withheld + b.withheld, paths: a.paths + b.paths, emails: a.emails + b.emails,
                    phones: a.phones + b.phones, ips: a.ips + b.ips, macs: a.macs + b.macs, urls: a.urls + b.urls,
                    names: a.names + b.names, hidden: a.hidden + b.hidden, hosts: a.hosts + b.hosts)
    }

    /// `rule count` pairs in a fixed order, for the manifest.
    public var rows: [(rule: String, count: Int)] {
        [("external text omitted", tainted), ("stored values withheld", withheld), ("paths", paths), ("emails", emails),
         ("phone numbers", phones), ("IP addresses", ips), ("MAC addresses", macs), ("URLs", urls), ("host names", hosts),
         ("owner names", names), ("hidden characters", hidden)]
    }
}

/// The scrub of one line of a shareable replay (spec §6.4.2; the order is pinned): 1 taint, 2 stored values, 3 paths,
/// 4 personal data and host names, 5 hidden characters. Pure.
public enum ReplayScrub {
    public static let taintedText = "[external text omitted]"
    public static let withheldText = "[withheld]"
    static let emailPattern = #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#

    public static func line(_ raw: String, tainted: Bool, ctx: ScrubContext, counts: inout ScrubCounts) -> String {
        // 1. Taint.
        if tainted { counts.tainted += 1; return taintedText }
        // 2. Stored values and secret patterns; no gate withholds everything. The shared gate reads the line's decoded forms
        // too (percent escapes, HTML references, backslash escapes, alone and chained: `TextGate.decodedForms`).
        guard let gate = ctx.gate, !gate.holdsSecret(raw), !gate.holdsSecret(GlobalSearch.TextGate.display(raw, inert: false)) else {
            counts.withheld += 1
            return withheldText
        }
        // 5 before 3–4 (gate fix): a line holding hidden characters is scrubbed as written and with them removed, as a reader
        // sees it, so one inside an email, an IP or a name (`ann\u{200B}smith@b.com`, `10.0.\u{200B}0.1`) hides nothing. When
        // the two agree but for the hidden characters, or the line without them holds nothing to scrub, the scrub as written
        // missed nothing: the line keeps them, marked (a bidi control beside an email is still shown). Else removing them
        // exposed something, and the line is the one without them; unless that one still shows something the scrub as written
        // took out (`9\u{200B}10.0.0.1` is no address without its hidden character): no version is safe, the line is withheld.
        let hidden = InvisibleMarkers.hiddenCount(raw)
        guard hidden > 0 else { return personalData(raw, ctx: ctx, counts: &counts) }
        counts.hidden += hidden
        func stripped(_ s: String) -> String { String(String.UnicodeScalarView(s.unicodeScalars.filter { !InvisibleMarkers.isHidden($0) })) }
        var seenCounts = ScrubCounts(), writtenCounts = ScrubCounts()
        let seen = personalData(stripped(raw), ctx: ctx, counts: &seenCounts)
        let removed = Removed()
        let written = personalData(raw, ctx: ctx, counts: &writtenCounts, removed: removed)
        if seenCounts == ScrubCounts() || PathBytes.equal(stripped(written), seen) {
            counts = counts + writtenCounts
            return InvisibleMarkers.marked(written)
        }
        if removed.texts.contains(where: { PathBytes.contains(seen, stripped($0)) }) {
            counts.withheld += 1
            return withheldText
        }
        counts = counts + seenCounts
        return seen
    }

    /// What one scrub took out of a line, to check that another version of the line does not show it. Never written anywhere.
    final class Removed { var texts: [String] = [] }

    /// Steps 3 (paths) and 4 (personal data and host names) of `line`.
    static func personalData(_ line: String, ctx: ScrubContext, counts: inout ScrubCounts, removed: Removed? = nil) -> String {
        var s = line
        // 3. Paths.
        s = rewritePaths(s, ctx: ctx, counts: &counts, removed: removed)
        // 4. Personal data: URLs first (they hold hosts and maybe an email), then emails, MACs, IPs, phones, hosts, names.
        s = replaceURLs(s, keep: ctx.keepHosts, counts: &counts, removed: removed)
        s = replace(s, emailPattern, with: "<email>", count: &counts.emails, removed: removed)
        s = replace(s, #"(?<![0-9A-Fa-f:\-])[0-9A-Fa-f]{2}(?:[:\-][0-9A-Fa-f]{2}){5}(?![0-9A-Fa-f:\-])"#, with: "<mac>", count: &counts.macs, removed: removed)
        s = replaceIPv6(s, counts: &counts, removed: removed)
        s = replace(s, #"(?<![\d.])(?:\d{1,3}\.){3}\d{1,3}(?![\d.])"#, with: "<ip>", count: &counts.ips, removed: removed) { m in
            m.split(separator: ".").allSatisfy { (Int($0) ?? 999) <= 255 }
        }
        s = replace(s, #"\+\d{1,3}(?:[ .\-]?\(?\d{1,4}\)?){2,5}\d"#, with: "<phone>", count: &counts.phones, removed: removed) { m in
            m.filter(\.isNumber).count >= 8
        }
        s = replace(s, #"(?<![\w(])\(?\d{3}\)?[ .\-]\d{3}[ .\-]\d{4}(?!\w)"#, with: "<phone>", count: &counts.phones, removed: removed)
        s = replaceHosts(s, ctx: ctx, counts: &counts, removed: removed)
        for name in ctx.ownerNames.map({ $0.trimmingCharacters(in: .whitespaces) }).filter({ !$0.isEmpty }).sorted(by: { $0.count > $1.count }) {
            let pattern = #"(?<![\w])"# + NSRegularExpression.escapedPattern(for: name) + #"(?![\w])"#
            s = replace(s, pattern, with: "owner", count: &counts.names, removed: removed, caseInsensitive: true)
        }
        return s
    }

    // MARK: Paths

    static func rewritePaths(_ s: String, ctx: ScrubContext, counts: inout ScrubCounts, removed: Removed?) -> String {
        var prefixes: [(String, String)] = []
        func add(_ root: String, _ name: String) {
            guard PathBytes.isAbsolute(root) else { return }
            for form in Set([PathBytes.trimmingTrailingSlashes(root), PathBytes.trimmingTrailingSlashes(SandboxPath.resolve(root))]) {
                prefixes.append((form, name))
            }
        }
        add(ctx.dataHome, "<brahma>")
        for w in ctx.workspaces { add(w, "<repo>") }
        add(ctx.home, "~")
        prefixes.sort { $0.0.utf8.count > $1.0.utf8.count }
        // As written first (a root may hold a space, `Application Support`), longest first; what is left of each path after
        // its root stays, and the token pass below skips it (it follows `>` or `~`).
        var s = s
        for (root, name) in prefixes where root.utf8.count > 1 {
            let pattern = #"(?<![\w.\-/])"# + NSRegularExpression.escapedPattern(for: root) + #"(?=/|$|[\s"'<>`()\[\]{},;:.!?])"#
            s = replace(s, pattern, with: name, count: &counts.paths, removed: removed)
        }
        // Fix round: a path right after a non-path delimiter (`see:/Users/bob/x`) is one too; `://` stays a URL's.
        return replace(s, #"(?:(?<![\w.~:/\-<>])|(?<=:)(?!//))/[^\s"'<>`()\[\]{},;]+"#, count: &counts.paths, removed: removed) { token in
            var path = token
            var trail = ""
            while let last = path.last, ".:!?".contains(last), path.count > 1 { trail = String(last) + trail; path.removeLast() }
            var best: (len: Int, out: String)?
            for form in Set([path, SandboxPath.resolve(path)]) {
                for (root, name) in prefixes {
                    guard let rest = PathBytes.equal(form, root) ? "" : PathBytes.dropping(form, dir: root).map({ "/" + $0 }) else { continue }
                    if best == nil || root.utf8.count > best!.len { best = (root.utf8.count, name + rest) }
                }
            }
            if let best { return best.out + trail }
            let parts = PathBytes.components(path)
            if parts.count >= 2, parts[0] == "Users" { return "~" + (parts.count > 2 ? "/" + parts.dropFirst(2).joined(separator: "/") : "") + trail }
            return "<path>" + trail
        }
    }

    // MARK: URLs and hosts

    static func replaceURLs(_ s: String, keep: Set<String>, counts: inout ScrubCounts, removed: Removed?) -> String {
        replace(s, #"\b[A-Za-z][A-Za-z0-9+.\-]*://[^\s<>"'`]+"#, count: &counts.urls, removed: removed) { url in
            guard let split = PathBytes.splitScheme(url) else { return "<host>" }
            var host = String(split.rest.prefix { !"/?#".contains($0) })
            if let at = host.lastIndex(of: "@") { host = String(host[host.index(after: at)...]) }
            if let colon = host.firstIndex(of: ":") { host = String(host[..<colon]) }
            let lower = host.lowercased()
            return keep.contains(where: { $0.lowercased() == lower }) ? split.scheme + "://" + lower : "<host>"
        }
    }

    /// Top-level domains a bare host name is recognized by (so `README.md` or `package.json` is not one).
    static let hostTLDs: Set<String> = ["com", "net", "org", "io", "dev", "app", "co", "ai", "edu", "gov", "us", "uk", "de", "fr",
                                        "jp", "cn", "in", "me", "info", "biz", "xyz", "cloud", "site", "tech", "page", "local",
                                        "internal", "lan", "eu", "ca", "au", "nl", "se", "ch", "es", "it", "ru", "br"]

    static func replaceHosts(_ s: String, ctx: ScrubContext, counts: inout ScrubCounts, removed: Removed?) -> String {
        var out = s
        let machine = ctx.machineNames.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.sorted { $0.count > $1.count }
        for name in machine {
            let pattern = #"(?<![\w.\-])"# + NSRegularExpression.escapedPattern(for: name) + #"(?![\w\-]|\.\w)"#
            out = replace(out, pattern, with: "<this-mac>", count: &counts.hosts, removed: removed, caseInsensitive: true)
        }
        return replace(out, #"(?<![\w.\-@<])(?:[A-Za-z0-9](?:[A-Za-z0-9\-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,24}(?![\w\-]|\.\w)"#,
                       count: &counts.hosts, removed: removed, caseInsensitive: false) { host in
            let lower = host.lowercased()
            if ctx.keepHosts.contains(where: { $0.lowercased() == lower }) { return host }
            guard let tld = lower.split(separator: ".").last.map(String.init), hostTLDs.contains(tld) else { return host }
            return tld == "local" ? "<this-mac>" : "<host>"
        }
    }

    static func replaceIPv6(_ s: String, counts: inout ScrubCounts, removed: Removed?) -> String {
        replace(s, #"(?<![\w:])(?:[0-9A-Fa-f]{0,4}:){2,7}[0-9A-Fa-f]{0,4}(?![\w:])"#, with: "<ip>", count: &counts.ips, removed: removed) { m in
            guard m.contains(where: \.isHexDigit) else { return false }
            let doubles = m.components(separatedBy: "::").count - 1
            guard doubles <= 1 else { return false }
            let groups = m.split(separator: ":", omittingEmptySubsequences: true)
            guard groups.allSatisfy({ $0.count <= 4 }) else { return false }
            return doubles == 1 ? groups.count < 8 : groups.count == 8
        }
    }

    // MARK: Regex helpers

    /// Replaces every match for which `accept` holds with `replacement`, counting each.
    static func replace(_ s: String, _ pattern: String, with replacement: String, count: inout Int, removed: Removed?, caseInsensitive: Bool = false,
                        accept: (String) -> Bool = { _ in true }) -> String {
        replace(s, pattern, count: &count, removed: removed, caseInsensitive: caseInsensitive) { accept($0) ? replacement : $0 }
    }

    /// Replaces each match with `transform(match)`; a match whose transform changes it is counted.
    static func replace(_ s: String, _ pattern: String, count: inout Int, removed: Removed?, caseInsensitive: Bool = false,
                        transform: (String) -> String) -> String {
        // Every pattern is a literal or escaped; one that does not compile withholds the line (never the raw text).
        let re: NSRegularExpression
        do { re = try NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : []) } catch {
            count += 1
            return ReplayScrub.withheldText
        }
        let ns = s as NSString
        var out = ""
        var last = 0
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let match = ns.substring(with: m.range)
            let new = transform(match)
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            out += new
            if new != match { count += 1; removed?.texts.append(match) }
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }
}
