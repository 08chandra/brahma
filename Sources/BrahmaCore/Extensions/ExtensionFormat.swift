import Foundation

// The extension package format (Task 5a, skill-only): a valid Claude Code plugin folder whose `.claude-plugin/plugin.json`
// holds exactly `name`, `version`, `description` and `author`, plus the optional `brahma.json` sidecar (5-lite subset) and
// the generated `ext.lock.json`. Everything here is pure data and hashing; the allowlist lives in `ExtensionValidator`.

/// The staging limits (global constraints table: `ExtensionLimits`).
public enum ExtensionLimits {
    public static let maxBytes = 20 * 1024 * 1024
    public static let maxFiles = 2000
    public static let maxDescription = 1024
    /// The largest text file the lint scans whole (bigger ones are hashed only).
    public static let maxScannedBytes = 2 * 1024 * 1024

    /// Unicode scalars that hide, pad or reorder text: zero-width and bidi controls, soft hyphen, word joiner, the C1 controls,
    /// line/paragraph separators, combining grapheme joiner, Hangul and Khmer fillers, Mongolian and musical format controls,
    /// variation selectors, and the tag characters (U+E0000–E007F, the "ASCII smuggling" carrier).
    public static func isHiddenOrBidi(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x200B...0x200F, 0x202A...0x202E, 0x2060...0x2064, 0x2066...0x2069, 0xFEFF, 0x00AD, 0x061C, 0x180E, 0xFFF9...0xFFFB,
             0x0080...0x009F, 0x2028, 0x2029, 0x034F, 0x115F, 0x1160, 0x3164, 0xFFA0, 0x17B4, 0x17B5, 0x180B...0x180D,
             0x1D173...0x1D17A, 0xFE00...0xFE0F, 0xE0100...0xE01EF, 0xE0000...0xE007F:
            return true
        default:
            return false
        }
    }

    /// The first line (1-based) of `text` holding a hidden scalar, or nil.
    public static func hiddenLine(in text: String) -> Int? {
        for (i, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
        where line.unicodeScalars.contains(where: isHiddenOrBidi) {
            return i + 1
        }
        return nil
    }

    /// Whether any string value in a decoded JSON tree holds a hidden scalar (keys included).
    public static func hasHidden(_ value: JSONValue) -> Bool {
        switch value {
        case .string(let s): return s.unicodeScalars.contains(where: isHiddenOrBidi)
        case .array(let a): return a.contains(where: hasHidden)
        case .object(let o): return o.contains { $0.key.unicodeScalars.contains(where: isHiddenOrBidi) || hasHidden($0.value) }
        default: return false
        }
    }

    /// A path component a package may use: no control, hidden or bidi character, no separator, not `.` or `..`.
    public static func isSafeName(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0") else { return false }
        return !name.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F || isHiddenOrBidi($0) }
    }
}

/// The id rule: `^[a-z][a-z0-9-]{0,39}$`, never containing `anthropic` or `claude`.
public enum ExtensionId {
    public static let pattern = "^[a-z][a-z0-9-]{0,39}$"

    public static func problem(_ id: String) -> String? {
        guard id.range(of: pattern, options: .regularExpression) != nil else {
            return "id '\(Store.flat(id, max: 60))' must match \(pattern)"
        }
        for word in ["anthropic", "claude"] where id.contains(word) { return "id '\(id)' may not contain '\(word)'" }
        return nil
    }

    public static func isValid(_ id: String) -> Bool { problem(id) == nil }
}

/// A pack's (or a grant's) reference to an extension: bound only when the installed record's verified publisher matches.
public struct ExtensionRef: Codable, Equatable, Hashable, Sendable {
    public var publisher: String
    public var id: String
    public var version: String? = nil

    public init(publisher: String, id: String, version: String? = nil) {
        self.publisher = publisher; self.id = id; self.version = version
    }

    /// `<publisher>/<id>`, the grant value form.
    public var key: String { "\(publisher)/\(id)" }

    /// Parses `<publisher>/<id>` (the publisher may itself hold `/` and `:`; the id is the last component).
    public static func parse(_ text: String) -> ExtensionRef? {
        guard let slash = text.lastIndex(of: "/") else { return nil }
        let publisher = String(text[..<slash]), id = String(text[text.index(after: slash)...])
        guard !publisher.isEmpty, ExtensionId.isValid(id), ExtensionPublisher.isValid(publisher) else { return nil }
        return ExtensionRef(publisher: publisher, id: id)
    }
}

/// Publisher values the installer writes (never read from a package).
public enum ExtensionPublisher {
    public static let brahma = "brahma"
    public static let local = "local"
    public static func company(_ slug: String) -> String { "company:\(slug)" }
    public static func claudeCode(marketplace: String) -> String { "third-party:claude-code/\(marketplace)" }

    /// `brahma` and `company:<slug>` parts mount on every profile; `third-party:*` and `local` only on Sandboxed (§4.4).
    public static func isFirstParty(_ publisher: String) -> Bool {
        publisher == brahma || publisher.hasPrefix("company:")
    }

    public static func isValid(_ publisher: String) -> Bool {
        publisher == brahma || publisher == local || publisher.hasPrefix("company:") || publisher.hasPrefix("third-party:")
    }
}

/// `.claude-plugin/plugin.json`: exactly the four keys.
public struct ExtensionManifest: Equatable, Sendable {
    public static let path = ".claude-plugin/plugin.json"
    public static let keys = ["name", "version", "description", "author"]

    public var name: String
    public var version: String
    public var description: String
    public var author: JSONValue

    public init(name: String, version: String, description: String, author: JSONValue) {
        self.name = name; self.version = version; self.description = description; self.author = author
    }

    /// The parsed manifest, the keys beyond the four, and the four that are missing or not of the right type.
    public struct Parsed: Sendable {
        public var manifest: ExtensionManifest?
        public var extraKeys: [String]
        public var problems: [String]
        public var object: [String: JSONValue]
    }

    public static func parse(_ data: Data) -> Parsed {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: data), let object = value.objectValue else {
            return Parsed(manifest: nil, extraKeys: [], problems: ["plugin.json is not a JSON object"], object: [:])
        }
        let extra = object.keys.filter { !keys.contains($0) }.sorted()
        var problems: [String] = []
        func text(_ key: String) -> String? {
            guard let v = object[key] else { problems.append("plugin.json lacks \(key)"); return nil }
            guard let s = v.stringValue else { problems.append("plugin.json \(key) must be a string"); return nil }
            return s
        }
        let name = text("name"), version = text("version"), description = text("description")
        guard let author = object["author"] else {
            problems.append("plugin.json lacks author")
            return Parsed(manifest: nil, extraKeys: extra, problems: problems, object: object)
        }
        if author.stringValue == nil, author.objectValue == nil { problems.append("plugin.json author must be a string or an object") }
        guard let name, let version, let description, problems.isEmpty else {
            return Parsed(manifest: nil, extraKeys: extra, problems: problems, object: object)
        }
        return Parsed(manifest: ExtensionManifest(name: name, version: version, description: description, author: author),
                      extraKeys: extra, problems: [], object: object)
    }

    /// The manifest of a package root; throws when it is missing or not the four keys.
    public static func read(_ root: URL) throws -> ExtensionManifest { try read(PackageRoot(root)) }

    /// The manifest, read through the package's root descriptor (S15-R2 round 3).
    static func read(_ package: PackageRoot) throws -> ExtensionManifest {
        guard let data = try package.read(path) else {
            throw ExtensionError.message("no \(path)")
        }
        let p = parse(data)
        guard let m = p.manifest else { throw ExtensionError.message(p.problems.joined(separator: "; ")) }
        return m
    }

    /// The four keys, sorted, pretty-printed.
    public func json() -> Data {
        let object: JSONValue = .object(["name": .string(name), "version": .string(version), "description": .string(description), "author": author])
        return ExtensionJSON.encode(object)
    }
}

/// Stable JSON encoding (sorted keys, pretty) for files the engine writes.
enum ExtensionJSON {
    static func encode<T: Encodable>(_ value: T) -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        return (try? e.encode(value)) ?? Data()
    }
}

/// `brahma.json`, the 5-lite subset: `brahma: 1`, `agentNetwork`, `requires.hostTools`, `suits.roles[].role` and `suits.tags`.
/// `connector` and `metering` are refused ("connector parts need a later Brahma (X-connectors)").
public struct BrahmaSidecar: Codable, Equatable, Sendable {
    public static let path = "brahma.json"
    public static let connectorRefusal = "connector parts need a later Brahma (X-connectors)"

    public var agentNetwork: [String] = []
    public var hostTools: [String] = []
    public var suitsRoles: [String] = []
    public var suitsTags: [String] = []

    public init(agentNetwork: [String] = [], hostTools: [String] = [], suitsRoles: [String] = [], suitsTags: [String] = []) {
        self.agentNetwork = agentNetwork; self.hostTools = hostTools; self.suitsRoles = suitsRoles; self.suitsTags = suitsTags
    }

    /// The sidecar and what is wrong with it (every problem refuses the package).
    public static func parse(_ data: Data) -> (sidecar: BrahmaSidecar?, problems: [String]) {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: data), let object = value.objectValue else {
            return (nil, ["brahma.json is not a JSON object"])
        }
        var problems: [String] = []
        if object["connector"] != nil || object["metering"] != nil { problems.append(connectorRefusal) }
        let allowed: Set<String> = ["brahma", "agentNetwork", "requires", "suits"]
        for key in object.keys.sorted() where !allowed.contains(key) && key != "connector" && key != "metering" {
            problems.append("brahma.json key '\(Store.flat(key, max: 40))' is not part of format 1")
        }
        if object["brahma"]?.numberValue != 1 { problems.append("brahma.json must declare \"brahma\": 1") }
        var s = BrahmaSidecar()
        if let net = object["agentNetwork"] {
            guard let list = net.arrayValue, list.allSatisfy({ $0.stringValue != nil }) else {
                problems.append("brahma.json agentNetwork must be a list of domains"); return (nil, problems)
            }
            for d in list.compactMap(\.stringValue) {
                do { try SandboxDomains.check(d); s.agentNetwork.append(SandboxDomains.normalize(d)) } catch {
                    problems.append("brahma.json agentNetwork: \(error)")
                }
            }
            s.agentNetwork = Array(Set(s.agentNetwork)).sorted()
        }
        if let requires = object["requires"] {
            guard let r = requires.objectValue, r.keys.allSatisfy({ $0 == "hostTools" }) else {
                problems.append("brahma.json requires may hold only hostTools"); return (nil, problems)
            }
            if let tools = r["hostTools"] {
                guard let list = tools.arrayValue, list.allSatisfy({ $0.stringValue != nil }) else {
                    problems.append("brahma.json requires.hostTools must be a list of names"); return (nil, problems)
                }
                for t in list.compactMap(\.stringValue) {
                    guard t.range(of: "^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}(>=[0-9][0-9.]*)?$", options: .regularExpression) != nil else {
                        problems.append("brahma.json hostTools: '\(Store.flat(t, max: 40))' is not a tool name"); continue
                    }
                    s.hostTools.append(t)
                }
            }
        }
        if let suits = object["suits"] {
            guard let o = suits.objectValue, o.keys.allSatisfy({ $0 == "roles" || $0 == "tags" }) else {
                problems.append("brahma.json suits may hold only roles and tags"); return (nil, problems)
            }
            for role in o["roles"]?.arrayValue ?? [] {
                guard let r = role.objectValue, r.keys.allSatisfy({ $0 == "role" }), let name = r["role"]?.stringValue else {
                    problems.append("brahma.json suits.roles entries hold only role"); continue
                }
                s.suitsRoles.append(name)
            }
            s.suitsTags = (o["tags"]?.arrayValue ?? []).compactMap(\.stringValue)
        }
        return (problems.isEmpty ? s : nil, problems)
    }

    public static func read(_ root: URL) -> (sidecar: BrahmaSidecar?, problems: [String])? {
        do { return read(try PackageRoot(root)) } catch { return nil }
    }

    /// The sidecar, read through the package's root descriptor (S15-R2 round 3); nil when it is missing or refused.
    static func read(_ package: PackageRoot) -> (sidecar: BrahmaSidecar?, problems: [String])? {
        guard let data = package.readIfPlain(path) else { return nil }
        return parse(data)
    }
}

/// What the lint worked out about a package (never authored): stored on the package row and in the lock.
public struct LintFacts: Codable, Equatable, Sendable {
    public struct Executes: Codable, Equatable, Sendable {
        public var bin = false
        public var scripts = false
        public var bangInjection = false
        public init(bin: Bool = false, scripts: Bool = false, bangInjection: Bool = false) {
            self.bin = bin; self.scripts = scripts; self.bangInjection = bangInjection
        }
    }
    public var executes = Executes()
    public var hosts: [String] = []
    public var alwaysOnTokens: Int = 0
    public var parts: [String] = []
    public var skills: [String] = []
    public var commands: [String] = []
    public var agents: [String] = []
    /// `<path>: <key>` for each frontmatter key stripped (or that `--fix` would strip).
    public var stripped: [String] = []
    public var hiddenUnicode: [String] = []

    public init() {}

    /// The part of the facts the lock carries.
    public struct LockSummary: Codable, Equatable, Sendable {
        public var executes: Executes
        public var hosts: [String]
        public var alwaysOnTokens: Int
    }
    public var lockSummary: LockSummary { LockSummary(executes: executes, hosts: hosts, alwaysOnTokens: alwaysOnTokens) }
}

/// `ext.lock.json` (format 1): generated, never hand-edited. `tools` is the connector `tools/list` slot, empty in 5-lite.
public struct ExtensionLock: Codable, Equatable, Sendable {
    public static let path = "ext.lock.json"

    public struct FileEntry: Codable, Equatable, Sendable {
        public var path: String
        /// `%04o` of the permission bits.
        public var mode: String
        public var sha256: String
    }

    public var format: Int = 1
    public var id: String
    public var version: String
    public var treeSha256: String
    public var files: [FileEntry]
    public var lint: LintFacts.LockSummary
    public var tools: [JSONValue] = []

    /// The regular files of a package root, sorted by path, with their modes and content hashes (the lock itself left out).
    /// A mode is recorded as `0755` when any execute bit is set, else `0644`: the read-only materialized copies (0555/0444)
    /// hash the same as the staged tree. Links and odd files are listed with `sha256` "-" so a tree holding one never
    /// hashes like a clean one.
    public static func entries(root: URL) throws -> [FileEntry] { try entries(package: PackageRoot(root)) }

    /// `entries`, every file read through the package's root descriptor (S15-R2 round 3): a file that is not this user's
    /// with one link (an owner file hard-linked in) is refused, so its hash never lands in a lock.
    static func entries(package: PackageRoot) throws -> [FileEntry] {
        var out: [FileEntry] = []
        for file in try package.files() {
            if file.relative == path { continue }
            switch file.kind {
            case .regular:
                guard let data = try package.read(file.relative) else {
                    throw ExtensionError.message("cannot read \(file.relative)")
                }
                out.append(FileEntry(path: file.relative, mode: (file.mode & 0o111) != 0 ? "0755" : "0644", sha256: SHA256.hex(data)))
            default:
                out.append(FileEntry(path: file.relative, mode: (file.mode & 0o111) != 0 ? "0755" : "0644", sha256: "-"))
            }
        }
        return out
    }

    /// The SHA-256 over the sorted `<relativePath> <mode> <sha256(content)>` lines, `ext.lock.json` excluded.
    public static func treeHash(root: URL) throws -> String {
        treeHash(entries: try entries(root: root))
    }

    public static func treeHash(entries: [FileEntry]) -> String {
        SHA256.hex(entries.map { "\($0.path) \($0.mode) \($0.sha256)\n" }.joined())
    }

    public static func generate(root: URL, id: String, version: String, lint: LintFacts) throws -> ExtensionLock {
        try generate(package: PackageRoot(root), id: id, version: version, lint: lint)
    }

    static func generate(package: PackageRoot, id: String, version: String, lint: LintFacts) throws -> ExtensionLock {
        let entries = try entries(package: package)
        return ExtensionLock(id: id, version: version, treeSha256: treeHash(entries: entries), files: entries, lint: lint.lockSummary)
    }

    /// The decoded lock, or nil when the file is missing, malformed or holds any key the format does not define (strict).
    public static func read(root: URL) -> ExtensionLock? {
        do { return read(package: try PackageRoot(root)) } catch { return nil }
    }

    static func read(package: PackageRoot) -> ExtensionLock? {
        guard let data = package.readIfPlain(path) else { return nil }
        return decode(data)
    }

    static let knownKeys: Set<String> = ["format", "id", "version", "treeSha256", "files", "lint", "tools"]
    static let fileKeys: Set<String> = ["path", "mode", "sha256"]
    static let lintKeys: Set<String> = ["executes", "hosts", "alwaysOnTokens"]
    static let executesKeys: Set<String> = ["bin", "scripts", "bangInjection"]

    static func decode(_ data: Data) -> ExtensionLock? {
        guard let tree = try? JSONDecoder().decode(JSONValue.self, from: data), let top = tree.objectValue,
              Set(top.keys).isSubset(of: knownKeys),
              let files = top["files"]?.arrayValue, files.allSatisfy({ Set($0.objectValue?.keys.map { $0 } ?? []).isSubset(of: fileKeys) }),
              let lint = top["lint"]?.objectValue, Set(lint.keys).isSubset(of: lintKeys),
              Set(lint["executes"]?.objectValue?.keys.map { $0 } ?? []).isSubset(of: executesKeys)
        else { return nil }
        return try? JSONDecoder().decode(ExtensionLock.self, from: data)
    }

    /// The canonical bytes (sorted keys, pretty, stable).
    public func canonical() -> Data { ExtensionJSON.encode(self) }

    public func write(to root: URL) throws { try write(to: PackageRoot(root)) }

    /// S15-R2 round 3: written through the package's root descriptor, to a fresh file renamed over `ext.lock.json` (a link
    /// at that name is refused; one planted after that look is replaced, never written through).
    func write(to package: PackageRoot) throws {
        try package.replace(Self.path, with: canonical())
    }

    /// Whether the lock file at `root` is exactly the canonical serialization of what lint generates (byte for byte), apart from
    /// `lint.alwaysOnTokens`, which only Claude's own `details` run knows. A file with an unknown key, a reformatted file or a
    /// changed entry never matches.
    public static func verify(root: URL, generated: ExtensionLock) -> Bool {
        do { return verify(package: try PackageRoot(root), generated: generated) } catch { return false }
    }

    static func verify(package: PackageRoot, generated: ExtensionLock) -> Bool {
        guard let data = package.readIfPlain(path), let have = decode(data),
              have.canonical() == data else { return false }
        var a = have, b = generated
        a.lint.alwaysOnTokens = 0; b.lint.alwaysOnTokens = 0
        return a.canonical() == b.canonical()
    }
}

/// One file of a package, as `PackageWalk` lists it.
struct PackageFile: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case regular, directory, link, other }
    var relative: String
    var url: URL
    var kind: Kind
    var mode: mode_t
    var size: Int64
    var nlink: Int
}

/// A package root opened ONCE (S15-R2 round 3, `EngineFiles.openAnchored`: `O_NOFOLLOW | O_DIRECTORY`; the parts above
/// the root are the caller's choice) and the descriptor every walk, read, write and rename under it is relative to. Every
/// directory on the way to a file is opened `openat(O_NOFOLLOW | O_DIRECTORY)` from that descriptor, the file `O_NOFOLLOW`,
/// and a file is used only when its open descriptor passes every `copyIssue` (regular, one link, this user's, the name still
/// its only link). The root is never re-resolved per file, so neither the root nor a directory under it swapped for a link
/// after it was opened (or walked) is ever followed.
public final class PackageRoot: @unchecked Sendable {
    let dir: EngineFiles.OpenDirectory
    public var url: URL { dir.shown }

    /// Ruling S15-R5: a folder the owner named (ext try, ext lint in every mode, a folder or bare-skill import), opened by a
    /// descriptor walk from `/` (`EngineFiles.openRealPath`): a link anywhere in the path but macOS's fixed system links
    /// refuses ("give the real path").
    public init(ownerPath url: URL) throws {
        do { dir = try EngineFiles.openRealPath(url) } catch let error as UnsafeEngineFile {
            throw ExtensionError.message("\(url.path) \(error.problem); refused")
        }
    }

    /// A folder the engine made (staged, materialized): opened once, no link at the root (`EngineFiles.openAnchored`).
    public init(_ url: URL) throws {
        do { dir = try EngineFiles.openAnchored(url) } catch let error as UnsafeEngineFile {
            throw ExtensionError.message("\(url.lastPathComponent) \(error.problem); refused")
        }
    }

    /// The package's entries, sorted by relative path (directories too when `includeDirectories`), as `PackageWalk` walks them.
    func files(includeDirectories: Bool = false) throws -> [PackageFile] {
        var out: [PackageFile] = []
        try PackageWalk.walk(dir, root: url, relative: "", into: &out, includeDirectories: includeDirectories, depth: 0)
        return out.sorted { $0.relative < $1.relative }
    }

    /// The regular file `relative` opened with `flags` and its `fstat`; nil when it does not exist. Throws `ExtensionError`
    /// for a link on the way or at the name and for every `copyIssue`. The caller closes the descriptor.
    func openFile(_ relative: String, flags: Int32) throws -> (fd: Int32, st: stat)? {
        do { return try EngineFiles.openFile(in: dir, relative: relative, flags: flags) } catch let error as UnsafeEngineFile {
            throw ExtensionError.message("\(relative) is not a plain file of this user (\(error.problem)); refused")
        }
    }

    /// At most `limit` bytes of the regular file `relative` (more is refused); nil when it does not exist.
    func read(_ relative: String, limit: Int = ExtensionLimits.maxBytes) throws -> Data? {
        guard let (fd, _) = try openFile(relative, flags: O_RDONLY) else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw ExtensionError.message("\(relative) is larger than \(limit) bytes") }
        return data
    }

    /// `read`, with a file that is missing or refused as nil (a caller that reports "cannot be read" itself).
    func readIfPlain(_ relative: String, limit: Int = ExtensionLimits.maxBytes) -> Data? {
        do { return try read(relative, limit: limit) } catch { return nil }
    }

    /// Whether anything (of any kind, never followed) is at `relative`.
    public func exists(_ relative: String) -> Bool { EngineFiles.exists(in: dir, relative: relative) }

    /// `data` as `relative`: a fresh file beside it renamed over it (a link at the name is refused, one planted later is
    /// replaced, never followed).
    func replace(_ relative: String, with data: Data, mode: mode_t = 0o644) throws {
        do { try EngineFiles.replaceFile(in: dir, relative: relative, data: data, mode: mode) } catch let error as UnsafeEngineFile {
            throw ExtensionError.message("cannot write \(relative) (\(error.problem))")
        }
    }

    /// Renames `from` to `to` (which must not exist).
    func rename(_ from: String, to: String) throws {
        do { try EngineFiles.renameFile(in: dir, from: from, to: to) } catch let error as UnsafeEngineFile {
            throw ExtensionError.message("cannot rename \(from) to \(to) (\(error.problem))")
        }
    }
}

/// Walks a package root without following links, sorted by relative path, directories included. S15-R2 round 3: from the
/// root's descriptor, opened once (`PackageRoot`); every directory is entered with `openat(O_NOFOLLOW | O_DIRECTORY)`
/// relative to its parent's descriptor (`EngineFiles.OpenDirectory.child`), listed through that descriptor, and each entry
/// looked at with `fstatat(AT_SYMLINK_NOFOLLOW)`, so a directory swapped for a link while the package is walked is refused,
/// never listed through. The listing only names entries: a caller reads a file through the same `PackageRoot`, never by
/// the `url` it lists (which is for messages).
enum PackageWalk {
    static func files(root: URL, includeDirectories: Bool = false) throws -> [PackageFile] {
        try PackageRoot(root).files(includeDirectories: includeDirectories)
    }

    static func walk(_ dir: EngineFiles.OpenDirectory, root: URL, relative: String, into out: inout [PackageFile],
                     includeDirectories: Bool, depth: Int) throws {
        guard depth < 32 else { throw ExtensionError.message("the package nests deeper than 32 directories") }
        let names: [String]
        do { names = try dir.names() } catch {
            throw ExtensionError.message("cannot list \(relative.isEmpty ? "the package" : relative) (\(error))")
        }
        for name in names.sorted() {
            let rel = relative.isEmpty ? name : relative + "/" + name
            guard let st = dir.status(of: name) else { throw ExtensionError.message("cannot stat \(rel)") }
            let kind: PackageFile.Kind
            switch st.st_mode & S_IFMT {
            case S_IFREG: kind = .regular
            case S_IFDIR: kind = .directory
            case S_IFLNK: kind = .link
            default: kind = .other
            }
            let file = PackageFile(relative: rel, url: root.appending(path: rel), kind: kind, mode: st.st_mode,
                                   size: Int64(st.st_size), nlink: Int(st.st_nlink))
            if kind == .directory {
                if includeDirectories { out.append(file) }
                let child: EngineFiles.OpenDirectory
                do { child = try dir.child(name) } catch let error as UnsafeEngineFile {
                    throw ExtensionError.message("\(rel) \(error.problem); refused")
                }
                try walk(child, root: root, relative: rel, into: &out, includeDirectories: includeDirectories, depth: depth + 1)
            } else {
                out.append(file)
            }
        }
    }
}

/// What the extension pipeline refuses with: lint issues, or one message.
public struct ExtensionError: Error, CustomStringConvertible, Sendable {
    public var issues: [LintIssue]
    public var text: String

    public init(issues: [LintIssue]) {
        self.issues = issues
        text = issues.map { "\($0.code) \($0.path)\($0.line.map { ":\($0)" } ?? ""): \($0.message)" }.joined(separator: "\n")
    }

    public static func message(_ text: String) -> ExtensionError { ExtensionError(issues: [], text: text) }

    private init(issues: [LintIssue], text: String) { self.issues = issues; self.text = text }

    public var description: String { text }
    public var message: String { text }
}
