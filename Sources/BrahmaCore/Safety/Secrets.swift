import Foundation
import BrahmaSafety

// MARK: Names and errors

public enum SecretError: Error, Equatable, Sendable, CustomStringConvertible {
    case invalidName
    /// The name is one the engine itself sets in a child's environment (PATH, BRAHMA_*, DYLD_*, ...).
    case reservedName
    /// A test key's name must be one `SecretName.isInjectable` accepts: it is put in agents' environments.
    case notInjectable
    /// A provider key (`Provider.isKeyName`: `ANTHROPIC_API_KEY`, `BRAHMA_KEY_*`) is engine-held only: never a test key.
    case providerKeyNotTest
    /// The name is in `SecretName.engineOnly` (Ruling X8-19): only engine ops read it; it can never be a test key.
    case engineOnly
    case emptyValue
    /// The value's bytes are not UTF-8 (refused at input; a stored one fails to load).
    case notUTF8
    case unknownCompany
    case notFound
    case vaultUnavailable
    case vaultFailed(String)
    /// The redactor has not loaded the secrets yet in this process: nothing redactable may be stored (fail closed).
    case secretsNotLoaded
    /// A non-interactive (background) read would have needed the owner's permission (a Keychain prompt).
    case needsPermission

    /// Plain text for the CLI and the app.
    public var message: String {
        switch self {
        case .invalidName: "invalid secret name: use A-Z, 0-9 and _, starting with a letter (2 to 64 characters)"
        case .reservedName: "that name is reserved: the engine sets it in every child's environment"
        case .notInjectable: "a test key's name must contain KEY, TOKEN or SECRET and must not be a variable that changes how programs run (GIT_*, SSH_*, DYLD_*, LD_*, NODE_*, PYTHON*, ...*PATH, ...*_OPTIONS, ...)"
        case .providerKeyNotTest: "a provider key (ANTHROPIC_API_KEY, BRAHMA_KEY_*) is engine-held only: it can never be a test key, which agents are given"
        case .engineOnly: "that secret is engine-only: only the engine's own GitHub and Linear operations read it, and it is never "
            + "put in an agent's environment; set it without --test"
        case .emptyValue: "the secret value is empty"
        case .notUTF8: "the secret value is not valid UTF-8 text"
        case .unknownCompany: "no such company"
        case .notFound: "no such secret"
        case .vaultUnavailable: "no secrets vault is available on this platform"
        case .vaultFailed(let detail): "the secrets vault failed: \(detail)"
        case .secretsNotLoaded: "secrets are not loaded yet; try again shortly"
        case .needsPermission: "reading it needs your permission; run `brahma secret load` or press Load secrets in the app"
        }
    }

    public var description: String { message }
}

public enum SecretName {
    /// `^[A-Z][A-Z0-9_]{1,63}$`, ASCII only.
    public static func isValid(_ name: String) -> Bool {
        let bytes = Array(name.utf8)
        guard (2...64).contains(bytes.count), (0x41...0x5A).contains(bytes[0]) else { return false }
        return bytes.allSatisfy { (0x41...0x5A).contains($0) || (0x30...0x39).contains($0) || $0 == 0x5F }
    }

    /// Whether a TEST key of this name may be put in an agent's (or a check's) environment. Two layers, both required:
    /// - allowlist: the name contains `KEY`, `TOKEN` or `SECRET` (names are upper-case already);
    /// - denylist, checked after it: variable families that change how a program runs or where it loads code from
    ///   (`GIT_SSH_COMMAND`, `LD_PRELOAD`, `DYLD_*`, `BASH_FUNC_*`, `NODE_OPTIONS`, `PYTHONPATH`, `PATH`, ...), the engine's and
    ///   Claude's own variables, and every name `ChildEnvironment` itself sets or passes through.
    /// The one check for test keys: `Store.setSecret(isTest: true)` refuses, and `ChildEnvironment.make` drops, any other name.
    public static func isInjectable(_ name: String) -> Bool {
        guard isValid(name), !engineOnly.contains(name) else { return false }
        guard name.contains("KEY") || name.contains("TOKEN") || name.contains("SECRET") else { return false }
        if deniedPrefixes.contains(where: name.hasPrefix) { return false }
        if deniedSuffixes.contains(where: name.hasSuffix) { return false }
        if deniedNames.contains(name) || ChildEnvironment.isReserved(name) { return false }
        return true
    }

    /// Ruling X8-19: secrets only the engine's own operations read (the PR push and the issue import), each into a
    /// `TokenHandle` at the moment of use. An explicit set, not a prefix rule: they are stored with `brahma secret set` (never
    /// `--test`), `isInjectable` refuses them, so no turn profile, `use_secret` grant or check environment ever carries one.
    public static let engineOnly: Set<String> = ["GITHUB_PUSH_TOKEN", "LINEAR_API_KEY"]

    /// From the security review, plus `SSL`/`OPENSSL` (TLS key logging and engine loading) and `LC_` (locale, passed through).
    static let deniedPrefixes = ["GIT_", "SSH_", "DYLD_", "LD_", "BASH_FUNC_", "CLAUDE_", "BRAHMA_", "ANTHROPIC_", "NODE_", "NPM_",
                                 "PYTHON", "PERL", "RUBY", "JAVA_", "XDG_", "SSL", "OPENSSL", "LC_"]
    /// From the security review, plus `FILE` (`SSLKEYLOGFILE`, `SSL_KEYLOG_FILE`: a path a program writes TLS keys to).
    static let deniedSuffixes = ["_OPTIONS", "LIB", "PATH", "FILE"]
    static let deniedNames: Set<String> = ["PATH", "HOME", "SHELL", "ENV", "BASH_ENV", "ZDOTDIR", "PROMPT_COMMAND", "IFS", "TMPDIR",
                                           "LANG", "TERM", "USER", "LOGNAME"]
}

/// Secret values are text: the redactor matches them in stored text, so bytes that are not UTF-8 are refused rather than
/// repaired (a repaired value would never match the real one).
public enum SecretValue {
    public static func decode(_ data: Data) throws -> String {
        guard let text = String(data: data, encoding: .utf8), Data(text.utf8) == data else { throw SecretError.notUTF8 }
        return text
    }
}

// MARK: Vaults

/// Where secret values live. The database holds only names and flags, never a value.
public protocol SecretVault: Sendable {
    func set(companyId: String, name: String, value: String) throws
    func value(companyId: String, name: String) throws -> String?
    /// Deleting a secret that is not there is not an error.
    func delete(companyId: String, name: String) throws
    /// The same store with reads that can never ask the owner (no Keychain prompt): what every background reader holds
    /// (the push dispatcher, the engine's redactor reloads). Stores that never prompt return themselves.
    func nonInteractive() -> any SecretVault
}

/// A vault whose items belong to the program that stored them, behind `SecretVault.valueAsOwner`.
package protocol OwnedSecretVault: SecretVault {
    func takeOver(companyId: String, name: String) throws -> OwnerSecretRead?
}

/// The app's vault: `brahma` stores and removes its items (`HelperSecretVault`), so they are the engine's from the start and
/// this process can't read them without asking the owner. The store therefore keeps the value of each secret it saves through
/// one (`Redactor.learn`), and reads a value it holds already from there.
package protocol DelegatedSecretVault: SecretVault {
    /// One test phone alert, sent by `brahma`, which is the program that can read the credentials. Throws `WorkError` with why not.
    func sendTestAlert() throws
}

/// What `SecretVault.valueAsOwner` read.
package struct OwnerSecretRead: Sendable {
    package var value: String
    /// Why the item could not be stored again, for the owner (never a value): the value is in this process's memory only.
    package var problem: String?

    package init(value: String, problem: String? = nil) {
        self.value = value
        self.problem = problem
    }
}

extension SecretVault {
    /// The owner's load (`brahma secret load`, and the engine's when the app asks it to; only ever in the `brahma` program):
    /// `value`, and when that needed the owner's answer, the item is stored again as `brahma`'s own, so that one Allow is
    /// enough for every later read by this build.
    package func valueAsOwner(companyId: String, name: String) throws -> OwnerSecretRead? {
        if let owned = self as? any OwnedSecretVault { return try owned.takeOver(companyId: companyId, name: name) }
        return try value(companyId: companyId, name: name).map { OwnerSecretRead(value: $0) }
    }
    public func nonInteractive() -> any SecretVault { self }
}

/// In-process storage for tests.
public final class MemoryVault: SecretVault, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]

    public init() {}

    private func key(_ companyId: String, _ name: String) -> String { "\(companyId):\(name)" }

    public func set(companyId: String, name: String, value: String) throws {
        lock.lock(); defer { lock.unlock() }
        values[key(companyId, name)] = value
    }

    public func value(companyId: String, name: String) throws -> String? {
        lock.lock(); defer { lock.unlock() }
        return values[key(companyId, name)]
    }

    public func delete(companyId: String, name: String) throws {
        lock.lock(); defer { lock.unlock() }
        values[key(companyId, name)] = nil
    }
}

/// Fails closed where no vault exists.
public struct UnavailableVault: SecretVault {
    public init() {}
    public func set(companyId: String, name: String, value: String) throws { throw SecretError.vaultUnavailable }
    public func value(companyId: String, name: String) throws -> String? { throw SecretError.vaultUnavailable }
    public func delete(companyId: String, name: String) throws { throw SecretError.vaultUnavailable }
}

/// The environment variable that picks a non-Keychain secret store for a dev/demo data home (`PlatformSecretVault`, in
/// BrahmaKeychain, is the one place that reads it; `MCPConfig` passes a `file` choice on to the turn's `brahma mcp`).
public enum SecretStore {
    public static let environmentVariable = "BRAHMA_SECRET_STORE"
}

/// Dev/demo/test store: one JSON file `<dataHome>/secrets/vault.json` (0600) in a 0700 directory, values base64-encoded
/// bytes. Selected only by `BRAHMA_SECRET_STORE=file`, which is refused for the default data home, so production always
/// uses the Keychain. Weaker than the Keychain: any process of the same user can read it.
///
/// Neither the directory nor the file may be a symbolic link (`O_NOFOLLOW`, `lstat`). Writes take an exclusive `flock` on
/// `vault.lock`, write a fresh 0600 temporary file (`O_EXCL`) and rename it over the old one, so a reader always sees a
/// whole file and two writers never lose each other's change.
public struct FileVault: SecretVault {
    public let home: URL

    public init(home: URL) { self.home = home }

    var directory: URL { home.appending(path: "secrets", directoryHint: .isDirectory) }
    var file: URL { directory.appending(path: "vault.json") }

    private struct Contents: Codable { var version = 1; var items: [String: String] = [:] }

    private static func key(_ companyId: String, _ name: String) -> String { "\(companyId):\(name)" }

    public func value(companyId: String, name: String) throws -> String? {
        guard let encoded = try read().items[Self.key(companyId, name)] else { return nil }
        guard let bytes = Data(base64Encoded: encoded) else { throw SecretError.vaultFailed("the stored value is corrupt") }
        return try SecretValue.decode(bytes)
    }

    public func set(companyId: String, name: String, value: String) throws {
        try setRaw(companyId: companyId, name: name, bytes: Data(value.utf8))
    }

    /// Stores raw bytes (tests use it to plant a value that is not UTF-8).
    func setRaw(companyId: String, name: String, bytes: Data) throws {
        try modify { $0.items[Self.key(companyId, name)] = bytes.base64EncodedString() }
    }

    public func delete(companyId: String, name: String) throws {
        try modify { $0.items[Self.key(companyId, name)] = nil }
    }

    private func modify(_ change: (inout Contents) -> Void) throws {
        try ensureDirectory()
        let lockFD = open(directory.appending(path: "vault.lock").path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lockFD >= 0 else { throw SecretError.vaultFailed("cannot open the vault lock (errno \(errno))") }
        defer { close(lockFD) }
        guard flock(lockFD, LOCK_EX) == 0 else { throw SecretError.vaultFailed("cannot lock the vault (errno \(errno))") }
        var contents = try read()
        change(&contents)
        let data = try JSONEncoder().encode(contents)
        let temp = directory.appending(path: ".vault.\(UUID().uuidString).json")
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw SecretError.vaultFailed("cannot write the vault (errno \(errno))") }
        let bytes = [UInt8](data)
        let written = bytes.withUnsafeBufferPointer { Foundation.write(fd, $0.baseAddress, $0.count) }
        let synced = fsync(fd) == 0
        close(fd)
        guard written == bytes.count, synced, rename(temp.path, file.path) == 0 else {
            unlink(temp.path)
            throw SecretError.vaultFailed("cannot write the vault")
        }
    }

    private func read() throws -> Contents {
        try checkDirectory()
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 {
            if errno == ENOENT { return Contents() }
            throw SecretError.vaultFailed("cannot open the vault (errno \(errno))")
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == getuid() else {
            throw SecretError.vaultFailed("the vault is not a regular file owned by this user")
        }
        let data = try handle.readToEnd() ?? Data()
        do {
            return try JSONDecoder().decode(Contents.self, from: data)
        } catch {
            throw SecretError.vaultFailed("the vault file is corrupt")
        }
    }

    /// The secrets directory, if it exists, must be a real directory (not a link).
    private func checkDirectory() throws {
        var st = stat()
        if lstat(directory.path, &st) != 0 {
            if errno == ENOENT { return }
            throw SecretError.vaultFailed("cannot inspect the vault directory (errno \(errno))")
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR else { throw SecretError.vaultFailed("the vault directory is not a directory") }
    }

    private func ensureDirectory() throws {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        if mkdir(directory.path, 0o700) != 0, errno != EEXIST {
            throw SecretError.vaultFailed("cannot create the vault directory (errno \(errno))")
        }
        try checkDirectory()
        guard chmod(directory.path, 0o700) == 0 else { throw SecretError.vaultFailed("cannot protect the vault directory") }
    }
}

/// Reads a secret value for `brahma secret set`.
public enum SecretInput {
    /// Everything on `handle`, minus one trailing newline (`\n` or `\r\n`). Other whitespace is part of the value. Bytes
    /// that are not UTF-8 are refused (`SecretError.notUTF8`).
    public static func read(from handle: FileHandle) throws -> String {
        var bytes = Array(try handle.readToEnd() ?? Data())
        // "\r\n" is a single Character in Swift, so trim bytes.
        if bytes.suffix(2) == [0x0D, 0x0A] { bytes.removeLast(2) } else if bytes.last == 0x0A { bytes.removeLast() }
        guard !bytes.isEmpty else { throw SecretError.emptyValue }
        return try SecretValue.decode(Data(bytes))
    }
}

// MARK: Short secrets (final wave B4 item 7)

/// The owner's warning when a short value they want protected is a common token (owner decision 11/22): a whole-token match on
/// it would withhold ordinary text wherever that token appears.
public enum ShortSecretAdvice {
    /// The system word list. A Mac or Linux without one still has `commonWords`.
    static let systemWords = "/usr/share/dict/words"
    nonisolated(unsafe) private static var dictionary: Set<String>?
    private static let lock = NSLock()

    /// Why protecting `value` as a whole token is unwise, or nil: all digits and at most 4 of them; a year (1900–2100); a
    /// dictionary word (the system word list, or the common words kept here when it can't be read).
    public static func warning(for value: String) -> String? { warning(for: value, words: words) }

    static func warning(for value: String, words: () -> Set<String>) -> String? {
        guard !value.isEmpty, value.count < Redactor.minLength else { return nil }
        if value.allSatisfy(\.isNumber) {
            if value.count == 4, let year = Int(value), (1900...2100).contains(year) { return "it is a year" }
            if value.count <= 4 { return "it is a short number" }
            return nil
        }
        if value.allSatisfy(\.isLetter), words().contains(value.lowercased()) { return "it is a dictionary word" }
        return nil
    }

    private static func words() -> Set<String> {
        lock.lock(); defer { lock.unlock() }
        if let dictionary { return dictionary }
        let set = words(at: systemWords)
        dictionary = set
        return set
    }

    /// The words shorter than `Redactor.minLength` of the list at `path`, or `commonWords` when it can't be read: the exemption
    /// for ordinary words never disappears with the file.
    static func words(at path: String) -> Set<String> {
        do {
            let words = Set(try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n")
                .filter { $0.count < Redactor.minLength }.map { $0.lowercased() })
            if !words.isEmpty { return words }
        } catch { FileHandle.standardError.write(Data("brahma: no word list at \(path); using the built-in common words\n".utf8)) }
        return commonWords
    }

    /// Common words of 3 to 7 letters: ordinary English, and what a company's own text is full of.
    static let commonWords = Set("""
        the and for are but not you all any can her was one our out day get has him his how man new now old see two way who boy did \
        its let put say she too use able about above accept access account across action active actual add added admin after again \
        against age agent agree ahead air alert allow almost alone along already also always amount and animal another answer anyone \
        app apply april area around arrive ask asked attack august author away baby back backup bad bank base basic batch battery bear \
        beat became become been before began begin behind being believe below best better between beyond big bill black block blood blue \
        board body book border both bottom box branch break bring brought brown budget bug build built business busy buy call called came \
        card care career carry case cat cause cell center central certain chain chair chance change channel charge chat check child \
        choice choose church city claim class clean clear click client close closed cloud club code coffee cold collect college color \
        come comment commit common company compare config connect contact content control copy correct cost could count country couple \
        course court cover create created credit cross culture cup current custom cut daily dark data date dead deal death debug decade \
        decide decision deep default degree delete deliver demo deploy design desk detail develop device dinner direct disk doctor \
        dog done door double doubt down draft draw dream drive driver drop drug due during each early earth east easy eat edge edit \
        editor effect effort eight either email empty enable end enemy energy engine english enjoy enough enter entire entry equal \
        error escape even evening event ever every exact example except expect expert explain export extra eye face fact factor fail \
        failed fair fall false family far fast faster father fear feature federal feed feel field fight figure file fill film filter \
        final finally find fine finger finish fire first fish five fix fixed flag flat flight floor flow folder follow food foot force \
        foreign forget form format former forward found four free friday friend from front full fund future game garden general girl \
        give glass global goal god gold good great green ground group grow growth guess guest guide gun guy hair half hand handle hang \
        happen happy hard have head health hear heart heat heavy help here hidden high history hit hold holder home hope horse hospital \
        host hot hotel hour house huge human hundred husband idea image impact import improve include index info input inside instead \
        into invite invoice issue item itself january job join july june just keep key keys kid kill kind kitchen know known label land \
        large last late later latest laugh launch law lawyer lay lead leader learn least leave left leg legal length less letter level \
        library license lie life light like likely limit line link linux list listen little live load local lock locked log login logo \
        long look lose loss lost lot love low lower machine made mail main major make manage manager many march mark market master match \
        matter maybe mean measure media medical meet meeting member memory menu merge message method middle might million mind minute \
        miss mobile mode model modern module moment monday money monitor month more morning most mother mouth move movie much music must \
        myself name nation natural nature near nearly need network never news next nice night nine none nor normal north note nothing \
        notice number object october off offer office officer often oil okay online only open option orange order other others outside \
        over own owner package page pain paint paper parent part partner party pass past patch path patient pattern pause pay payment \
        peace pending people per perfect perhaps period person phone photo pick picture piece pink place plan plant platform play player \
        plugin point police policy poor popular port post power present press pretty price print private problem process produce product \
        profile program project prompt proof protect proud prove public pull purple push quality queue quick quickly quiet quite race \
        radio raise random range rate rather reach read reader ready real really reason receive recent record red reduce release relate \
        remain remind remote remove rename repeat reply report request require reset rest result retry return reveal review rich right \
        ring rise risk river road rock role room root round route row rule run running safe said same sample sandbox save saved scale \
        scan scene school science scope score screen script search season seat second secret section secure security seek seem select \
        sell send senior sense serious serve server service session set seven several shake share shared sheet shell ship shirt shoot \
        shop short shot should show shown shut sick side sign signal silver similar simple simply since sing single sister site six \
        size skill skin sleep slow small smile social socket soft some someone son song soon sort sound source south space speak special \
        speech speed spend sport spring square stable staff stage stand standard star start state status stay step still stock stop \
        store story street strong student study stuff style subject submit success such sudden suffer sugar suggest summary summer sun \
        sunday support sure surface switch symbol sync system table tag take taken talk target task teacher team tell ten tenant term \
        test tested text than thank that their them then theory there these they thing think third this those though thought three \
        through throw ticket time tired title today token told tomorrow tonight tool top total touch toward town track trade traffic \
        train travel treat tree trial trip trouble true trust truth try tuesday turn twelve twenty type under unique unit until update \
        upgrade upload upon user usual usually vacation valid value various vault verify version very video view visit voice vote wait \
        walk wall want war warning watch water weak weapon wear web website week weight welcome well went were west what when where \
        which while white whole whom whose why wide wife will win wind window winter wish with within without woman women wonder word \
        words work worker working world worry would write writer wrong yard yeah year yellow yes yesterday yet york young your yourself zero hello please sorry staging thanks apple banana coconut honey lemon melon tomato
        """.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init).filter { $0.count < Redactor.minLength })

    /// What the owner is told when a value shorter than `Redactor.minLength` is stored with (or without) the opt-in.
    public static func note(value: String, protected: Bool) -> String {
        guard value.count < Redactor.minLength else { return "" }
        if protected {
            let why = warning(for: value).map { " Careful: \($0), so ordinary text with that word is withheld too." } ?? ""
            return "short value: protected as an exact whole word in everything agents and you are shown.\(why)"
        }
        return "note: values shorter than \(Redactor.minLength) characters are not redacted from messages and logs (opt in with --protect-short)"
    }
}

// MARK: Redactor

/// Replaces secret values with `[redacted NAME]` in any text that is about to be stored. Values shorter than
/// `minLength` are not redacted (they would mangle ordinary text). Three forms of each value are matched: raw,
/// percent-encoded and as `JSONEncoder` writes it inside a string (with and without escaped slashes). Longest first.
public final class Redactor: @unchecked Sendable {
    public static let minLength = 8

    // MARK: Protected short values (final wave B4 item 7, owner decision 11/22)

    private static let shortLock = NSLock()
    nonisolated(unsafe) private static var protectedShort = Set<String>()

    /// The values shorter than `minLength` the owner opted in to protect (`SecretMeta.protectShort`), as this process has loaded
    /// them: every loader of stored values (`Store.reloadRedactorIfNeeded` through `install`, `Store.knownSecretValues(companyId:vault:)`,
    /// `setSecret`) registers them, and every gate (`Redactor.apply`, `ContentScan.redact`, `SecretGate`, `GlobalSearch.TextGate`)
    /// matches a known value that is registered here as an exact whole token. The set only grows while the process runs: a value
    /// once protected stays protected (fail closed); nothing an agent does reaches it.
    public static func protectShortValues(_ values: Set<String>) {
        guard !values.isEmpty else { return }
        shortLock.lock(); defer { shortLock.unlock() }
        protectedShort.formUnion(values.filter { !$0.isEmpty })
    }

    public static func isProtectedShort(_ value: String) -> Bool {
        shortLock.lock(); defer { shortLock.unlock() }
        return protectedShort.contains(value)
    }

    /// Whether a known value is gated at all: long enough, or a protected short one.
    public static func gates(_ value: String) -> Bool { value.count >= minLength || isProtectedShort(value) }

    /// A character that continues a token: a letter, a digit, `_`, or a mark (a combining character never ends a token).
    static func isWordScalar(_ s: Unicode.Scalar) -> Bool {
        s.properties.isAlphabetic || s.properties.numericType != nil || s == "_" || s.properties.generalCategory == .nonspacingMark
            || s.properties.generalCategory == .spacingMark || s.properties.generalCategory == .enclosingMark
    }

    /// Every range of `needle` in `text` that is a whole token (not a word character on either side), left to right.
    static func wholeTokenRanges(of needle: String, in text: NSString) -> [NSRange] {
        guard !needle.isEmpty else { return [] }
        var out: [NSRange] = []
        var search = NSRange(location: 0, length: text.length)
        while search.length > 0 {
            let r = text.range(of: needle, options: .literal, range: search)
            guard r.location != NSNotFound else { break }
            let before: Unicode.Scalar? = r.location > 0 ? scalar(text, before: r.location) : nil
            let afterAt = NSMaxRange(r)
            let after: Unicode.Scalar? = afterAt < text.length ? scalar(text, at: afterAt) : nil
            let whole = !(before.map(isWordScalar) ?? false) && !(after.map(isWordScalar) ?? false)
            if whole { out.append(r) }
            // FW-7b (4): past a rejected occurrence by one character only, so an overlapping whole occurrence is still found.
            let next = whole ? NSMaxRange(r) : r.location + 1
            search = NSRange(location: next, length: text.length - next)
        }
        return out
    }

    private static func scalar(_ text: NSString, at i: Int) -> Unicode.Scalar? {
        let c = text.character(at: i)
        if UTF16.isLeadSurrogate(c), i + 1 < text.length, UTF16.isTrailSurrogate(text.character(at: i + 1)) {
            return UTF16.decode(UTF16.EncodedScalar([c, text.character(at: i + 1)]))
        }
        return Unicode.Scalar(c)
    }

    private static func scalar(_ text: NSString, before i: Int) -> Unicode.Scalar? {
        let c = text.character(at: i - 1)
        if UTF16.isTrailSurrogate(c), i >= 2, UTF16.isLeadSurrogate(text.character(at: i - 2)) {
            return UTF16.decode(UTF16.EncodedScalar([text.character(at: i - 2), c]))
        }
        return Unicode.Scalar(c)
    }

    /// Whether `text` holds `needle` as a whole token.
    public static func holdsWholeToken(_ text: String, _ needle: String) -> Bool { !wholeTokenRanges(of: needle, in: text as NSString).isEmpty }

    /// `text` with every whole-token occurrence of `needle` replaced.
    static func replacingWholeTokens(in text: String, _ needle: String, with replacement: String) -> String {
        let ns = text as NSString
        let ranges = wholeTokenRanges(of: needle, in: ns)
        guard !ranges.isEmpty else { return text }
        return text.replacing(ranges.compactMap { r in RedactionMarkers.offsets(r, in: text).map { ($0, replacement) } })
    }

    /// Whether `bytes` hold `form` as a whole token. FW-7b (3): the neighbours are read as UTF-8 scalars under the one word rule
    /// (`isWordScalar`); a neighbour that does not decode (a stray byte) is a boundary, so the hit is reported.
    public static func holdsWholeToken(_ form: [UInt8], in bytes: ArraySlice<UInt8>) -> Bool {
        guard !form.isEmpty, bytes.count >= form.count else { return false }
        var i = bytes.startIndex
        while i + form.count <= bytes.endIndex {
            if bytes[i..<(i + form.count)].elementsEqual(form),
               isWholeToken(i..<(i + form.count), in: bytes) { return true }
            i += 1
        }
        return false
    }

    /// The scalar whose last byte is at `end - 1`, or nil at the start of the slice or when the bytes there do not decode.
    static func scalarBefore(_ bytes: ArraySlice<UInt8>, _ end: Int) -> Unicode.Scalar? {
        guard end > bytes.startIndex else { return nil }
        var start = end - 1
        // Back over continuation bytes (10xxxxxx) to the lead byte, at most 3 of them.
        var steps = 0
        while start > bytes.startIndex, bytes[start] & 0xC0 == 0x80, steps < 3 { start -= 1; steps += 1 }
        return decodeOne(bytes[start..<end])
    }

    /// The scalar that starts at `start`, or nil at the end of the slice or when the bytes there do not decode.
    static func scalarAt(_ bytes: ArraySlice<UInt8>, _ start: Int) -> Unicode.Scalar? {
        guard start < bytes.endIndex else { return nil }
        let lead = bytes[start]
        let length = lead < 0x80 ? 1 : lead & 0xE0 == 0xC0 ? 2 : lead & 0xF0 == 0xE0 ? 3 : lead & 0xF8 == 0xF0 ? 4 : 1
        return decodeOne(bytes[start..<min(start + length, bytes.endIndex)])
    }

    /// Exactly one scalar from `slice`, or nil (the replacement character means the bytes did not decode).
    private static func decodeOne(_ slice: ArraySlice<UInt8>) -> Unicode.Scalar? {
        let scalars = String(decoding: slice, as: UTF8.self).unicodeScalars
        guard scalars.count == 1, let s = scalars.first, s != "\u{FFFD}" else { return nil }
        return s
    }

    /// The shortest form of a long value that is protected (`protectDerivedForms`).
    static let derivedMinLength = 4

    /// FW-7b (5): the forms a gate derives from a protected short value (its display spellings, its encodings) are protected
    /// too, decided from the original: a short derived form joins the protected set (a long one is gated by its length).
    /// Plan O gate fix round 2: so does a short form of a long value (`ab      cd`, drawn `ab cd`; `%41%42%43%44`, read `ABCD`):
    /// it is what a reader sees of the value. Not one under `derivedMinLength` characters, nor a common word, year or
    /// number (`ShortSecretAdvice`): matched as whole tokens those would take ordinary text out.
    public static func protectDerivedForms(of value: String, _ forms: [String]) {
        let short = forms.filter { !$0.isEmpty && $0.count < minLength }
        guard !short.isEmpty else { return }
        if isProtectedShort(value) { return protectShortValues(Set(short)) }
        guard value.count >= minLength else { return }
        protectShortValues(Set(short.filter { $0.count >= derivedMinLength && ShortSecretAdvice.warning(for: $0) == nil }))
    }

    private let lock = NSLock()
    private var entries: [(needle: String, replacement: String, whole: Bool)] = []
    /// The redaction markers these entries write that a needle could match (`RedactionMarkers`): never redacted again.
    private var markers: [String] = []
    /// The values behind `entries`, and the shared gate over them, built on the first `readerGate()` after a load.
    private var gateValues: [(name: String, value: String)] = []
    private var gate: GlobalSearch.TextGate?
    private var currentVersion = ""
    private var loadedOnce = false
    private var failed: [String] = []
    private var cache: [String: Loaded] = [:]
    private var logged: Set<String> = []
    private var noticeOpen = false
    private var failures: [Failure] = []
    private var tickets = 0
    private var installedTicket = 0
    /// Serializes whole reloads (metadata read, vault reads, install) of one store. `ownerLoadSecrets` bumps the secrets'
    /// `updatedAt` outside it and then takes it through `reloadRedactorIfNeeded`; recursive only so a reentrant caller can
    /// never deadlock on it.
    private let reloadLock = NSRecursiveLock()
    private var loader: (@Sendable () -> Void)?
    private var loaderTried = false
    // Background-read backoff (awake time): after a load with failures, the next background read waits `firstRetry`,
    // doubling to `maxRetry`; a different secrets version retries at once and restarts it.
    private var retryClock: @Sendable () -> TimeInterval = { AwakeTime.uptime() }
    private var attemptedVersion: String?
    private var retryDelay: TimeInterval = 0
    private var nextRetryAt: TimeInterval?
    public static let firstRetry: TimeInterval = 5
    public static let maxRetry: TimeInterval = 300

    /// Values this process saved itself (`learn`) that no load has picked up yet. Apart from `cache`, so that a load already
    /// under way, which installs the set it started from, does not lose them.
    private var learned: [String: Loaded] = [:]

    /// One loaded value: the secret's name and the `updatedAt` it was loaded for (a retry reads only what failed or changed).
    public struct Loaded: Equatable, Sendable {
        public var name: String
        public var updatedAt: Date
        public var value: String
        /// Final wave B4 item 7: the owner opted in to protect this (short) value as a whole token.
        public var protectShort: Bool
        public init(name: String, updatedAt: Date, value: String, protectShort: Bool = false) {
            self.name = name; self.updatedAt = updatedAt; self.value = value; self.protectShort = protectShort
        }
    }

    public init() {}

    /// The secrets version of the last COMPLETE load (every secret's value loaded); "" before one.
    public var version: String {
        lock.lock(); defer { lock.unlock() }
        return currentVersion
    }

    /// Whether a complete load has happened in this process (a database with no secrets at open counts as one). Until
    /// then `Store.redact` throws: nothing redactable is stored unredacted (fail closed).
    public var hasLoaded: Bool {
        lock.lock(); defer { lock.unlock() }
        return loadedOnce
    }

    /// The secrets whose values did not load at the last load (sorted names); they are retried on the next reload.
    public var failedNames: [String] {
        lock.lock(); defer { lock.unlock() }
        return failed
    }

    /// Replaces the whole set of values: a complete load of `version` (an empty one at open, a pinned value of a release or
    /// probe step). Its forms come from `scanForms(of:)`: never fewer than every form.
    public func update(_ values: [(name: String, value: String)], version: String) {
        let built = Self.build(values, forms: Self.scanForms(of:))
        lock.lock(); defer { lock.unlock() }
        tickets += 1
        installedTicket = tickets
        entries = built
        markers = Self.ownMarkers(values.map(\.name), matched: built)
        gateValues = values
        gate = nil
        currentVersion = version
        loadedOnce = true
        failed = []
        failures = []
        cache = [:]
    }

    /// Installs a load: `loaded` are the values to redact (keyed `<companyId>:<name>`), `failed` the names that did not
    /// load. `version` is set (and the load counts as complete) only when nothing failed.
    /// Why one secret did not load: a read that needed the owner's permission (`brahma secret load` fixes it) or anything
    /// else (a missing item, a value that is not UTF-8, a vault error).
    public struct Failure: Equatable, Sendable {
        public var name: String
        public var reason: String
        public var needsPermission: Bool
    }

    /// Runs a whole reload under the store's reload lock.
    func withReloadLock<T>(_ body: () throws -> T) rethrows -> T {
        reloadLock.lock(); defer { reloadLock.unlock() }
        return try body()
    }

    /// A ticket for a load about to read the metadata: `install` rejects a load whose ticket is older than the installed one.
    public func beginLoad() -> Int {
        lock.lock(); defer { lock.unlock() }
        tickets += 1
        return tickets
    }

    /// Installs a load: `loaded` are the values to redact (keyed `<companyId>:<name>`), `failed` the names that did not
    /// load. `version` is set (and the load counts as complete) only when nothing failed. Returns false, changing nothing,
    /// when `ticket` is older than the installed load's: a slow, stale result never replaces a newer one.
    /// Throws, changing nothing, when a value's forms cannot be built (the load refuses; S4 fix round 1).
    @discardableResult
    public func install(loaded: [String: Loaded], failed failedNames: [String], version: String?, ticket: Int? = nil,
                        failures details: [Failure] = []) throws -> Bool {
        // FW-B4 item 7: the protected short values are registered first (the set only grows, so a load that then refuses
        // below leaves more protected, never less: fail closed).
        Self.protectShortValues(Set(loaded.values.filter(\.protectShort).map(\.value)))
        let built = try Self.build(loaded.values.sorted { $0.name < $1.name }.map { ($0.name, $0.value) }, forms: Self.forms(of:))
        lock.lock(); defer { lock.unlock() }
        if let ticket { guard ticket >= installedTicket else { return false } }
        // A value saved here since the load began is not in it, and stays redacted beside what it read.
        let own = learned.filter { key, own in
            guard let load = loaded[key] else { return true }
            return load.updatedAt < own.updatedAt
        }
        let values = (Array(loaded.values) + own.values).sorted { $0.name < $1.name }.map { ($0.name, $0.value) }
        let needles = own.isEmpty ? built : try Self.build(values, forms: Self.forms(of:))
        if let ticket { installedTicket = ticket }
        learned = own
        failures = details
        entries = needles
        markers = Self.ownMarkers(values.map(\.0), matched: needles)
        gateValues = values
        gate = nil
        cache = loaded
        failed = failedNames
        if let version {
            currentVersion = version
            loadedOnce = true
        }
        return true
    }

    /// A one-shot loader (`Store.redactorLoader`): the CLI's lazy load of the secrets.
    var lazyLoader: (@Sendable () -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return loader }
        set { lock.lock(); defer { lock.unlock() }; loader = newValue; loaderTried = false }
    }

    /// The loader, the first time it is asked for; nil afterwards (it runs at most once).
    func takeLoader() -> (@Sendable () -> Void)? {
        lock.lock(); defer { lock.unlock() }
        guard !loaderTried, let loader else { return nil }
        loaderTried = true
        return loader
    }

    /// Replaces the awake-time clock the retry backoff runs on (tests).
    public func setRetryClock(_ clock: @escaping @Sendable () -> TimeInterval) {
        lock.lock(); defer { lock.unlock() }
        retryClock = clock
    }

    /// Whether a background read for `version` may run now: always for a version not attempted yet, else once the backoff
    /// has passed.
    func retryDue(version: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard version == attemptedVersion, let next = nextRetryAt else { return true }
        return retryClock() >= next
    }

    /// Records a load attempt of `version`: a failed one schedules the next background read (5 s, doubling to 5 min; a new
    /// version starts over), a complete one clears the backoff.
    func recordAttempt(version: String, failed: Bool) {
        lock.lock(); defer { lock.unlock() }
        if version != attemptedVersion { retryDelay = 0 }
        attemptedVersion = version
        if failed {
            retryDelay = retryDelay == 0 ? Self.firstRetry : min(retryDelay * 2, Self.maxRetry)
            nextRetryAt = retryClock() + retryDelay
        } else {
            retryDelay = 0
            nextRetryAt = nil
        }
    }

    /// Opens a hold episode (returns true the first time, so its owner notice is written once) or closes it when `held` is false.
    func holdEpisode(held: Bool) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard held else { noticeOpen = false; return false }
        if noticeOpen { return false }
        noticeOpen = true
        return true
    }

    /// Why each secret in `failedNames` did not load (by name).
    /// The failures of the last installed load (names and reasons, never values).
    public var lastFailures: [Failure] {
        lock.lock(); defer { lock.unlock() }
        return failures
    }

    func cachedValues() -> [String: Loaded] {
        lock.lock(); defer { lock.unlock() }
        return cache.merging(learned) { $1 }
    }

    /// Takes in a value this process has just saved (`key` is `<companyId>:<name>`): redacted from now on, and held for the next
    /// load, which then reads no vault for it. It completes no load and changes no version. A value whose forms cannot be
    /// built is refused by that load, as any other.
    func learn(_ key: String, _ value: Loaded) {
        if value.protectShort { Self.protectShortValues([value.value]) }
        let built: [(needle: String, replacement: String, whole: Bool)]
        do { built = try Self.build([(value.name, value.value)], forms: Self.forms(of:)) } catch { built = [] }
        lock.lock(); defer { lock.unlock() }
        learned[key] = value
        entries = (entries + built).sorted { $0.needle.utf8.count > $1.needle.utf8.count }
        gateValues.append((value.name, value.value))
        markers = Self.ownMarkers(gateValues.map(\.name), matched: entries)
        gate = nil
    }

    /// Drops what `learn` held for `key`: the save was undone, or the secret removed. What is redacted stays until the next load.
    func unlearn(_ key: String) {
        lock.lock(); defer { lock.unlock() }
        learned[key] = nil
    }

    /// Which of `failures` (keys) have not been logged yet; remembers them, and forgets keys that are no longer failing.
    func unlogged(_ failures: Set<String>) -> Set<String> {
        lock.lock(); defer { lock.unlock() }
        let fresh = failures.subtracting(logged)
        logged = failures
        return fresh
    }

    /// The needles of `values`, each value in every form `forms` gives.
    private static func build(_ values: [(name: String, value: String)],
                              forms: (String) throws -> [String]) rethrows -> [(needle: String, replacement: String, whole: Bool)] {
        var built: [(needle: String, replacement: String, whole: Bool)] = []
        var seen = Set<[UInt8]>()   // bytes: two spellings of one character are two needles
        for (name, value) in values where Self.gates(value) {
            // Final wave B4 item 7: a protected short value is matched as a whole token, in every form.
            let whole = value.count < Self.minLength
            for form in try forms(value) where seen.insert(Array(form.utf8)).inserted {
                built.append((form, "[redacted \(name)]", whole))
            }
        }
        built.sort { $0.needle.utf8.count > $1.needle.utf8.count }
        return built
    }

    private static func ownMarkers(_ names: [String], matched entries: [(needle: String, replacement: String, whole: Bool)]) -> [String] {
        RedactionMarkers.all(names: Set(names)).filter { marker in entries.contains { holds(marker as NSString, $0.needle) } }
    }

    /// Whether `needle` is in `text`, code unit by code unit (`String.contains` takes characters: it misses a value with a
    /// combining mark after it).
    private static func holds(_ text: NSString, _ needle: String) -> Bool {
        text.range(of: needle, options: .literal).location != NSNotFound
    }

    private func snapshot() -> [(needle: String, replacement: String, whole: Bool)] {
        lock.lock(); defer { lock.unlock() }
        return entries
    }

    /// The values loaded, each with its secret's name, for the file scans that name what they find and never the value.
    var knownValues: [(name: String, value: String)] { lock.withLock { gateValues } }

    /// Whether nothing is loaded to redact.
    var holdsNoValue: Bool {
        lock.lock(); defer { lock.unlock() }
        return entries.isEmpty
    }

    /// The shared gate over the loaded values (`applyForReader`). Built under the lock, once per load.
    func readerGate() -> GlobalSearch.TextGate {
        lock.lock(); defer { lock.unlock() }
        if let gate { return gate }
        let built = GlobalSearch.TextGate(knownValues: gateValues)
        gate = built
        return built
    }

    public func apply(_ s: String) -> String {
        let markers = lock.withLock { self.markers }
        var out = s
        for e in snapshot() where Self.holds(out as NSString, e.needle) {
            let own = RedactionMarkers.ranges(of: markers, in: out)
            if !own.isEmpty {
                // A marker that spells this value stays as it is; what it stands for is gone already.
                let ns = out as NSString
                let text = out
                let found = (e.whole ? Self.wholeTokenRanges(of: e.needle, in: ns) : ContentScan.literalRanges(of: e.needle, in: ns))
                    .compactMap { RedactionMarkers.offsets($0, in: text) }
                out = out.replacing(RedactionMarkers.outside(own, found) { $0 }.map { ($0, e.replacement) })
            } else {
                out = e.whole ? Self.replacingWholeTokens(in: out, e.needle, with: e.replacement)
                    : out.replacingOccurrences(of: e.needle, with: e.replacement, options: .literal)
            }
        }
        return out
    }

    /// Redacts every string leaf and every object key (`applyForReader`: its one caller writes a transcript an owner reads;
    /// a leaf loses only the span that spells a value, so the JSON stays JSON). Numbers, booleans and nulls are left alone. When a redacted key
    /// collides with another key of the same object, it gets a ` #2`, ` #3`, … suffix, so no member is dropped.
    public func applyJSON(_ v: JSONValue) -> JSONValue {
        switch v {
        case .string(let s): return .string(applyForReader(s))
        case .array(let a): return .array(a.map(applyJSON))
        case .object(let o):
            var out: [String: JSONValue] = [:]
            // Unchanged keys first, so a key that needed no redaction always keeps its exact name.
            let keyed = o.map { (original: $0.key, redacted: applyForReader($0.key), value: $0.value) }
            for member in keyed where member.redacted == member.original { out[member.original] = applyJSON(member.value) }
            for member in keyed.filter({ $0.redacted != $0.original }).sorted(by: { $0.original < $1.original }) {
                var key = member.redacted, n = 2
                while out[key] != nil { key = "\(member.redacted) #\(n)"; n += 1 }
                out[key] = applyJSON(member.value)
            }
            return .object(out)
        case .number, .bool, .null: return v
        }
    }

    /// Rewrites the file in place (same inode and permissions) when it contains a secret. Works on bytes, so a file
    /// with invalid UTF-8 keeps its other bytes exactly. Throws when the file cannot be read or written, and refuses a
    /// path that is not a regular file (a link planted where a check log should be is never written through).
    /// A span that still spells a value in an encoded form is replaced too (`TextGate.withholdingEncoded`), unless the engine
    /// reads the file itself (`parsed`: it is gated where its text is shown).
    public func scrubFile(_ url: URL, parsed: Bool = false) throws {
        // A redactor that has not loaded cannot tell what to scrub: refusing is the only safe answer (the caller withholds the file).
        guard hasLoaded else { throw SecretError.secretsNotLoaded }
        var st = stat()
        guard lstat(url.path, &st) == 0 else { throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: url.path]) }
        guard (st.st_mode & S_IFMT) == S_IFREG else { throw CocoaError(.fileReadUnsupportedScheme, userInfo: [NSFilePathErrorKey: url.path]) }
        let original = try Data(contentsOf: url)
        let data = scrubbed(original, parsed: parsed)
        guard data != original else { return }
        let handle = try FileHandle(forWritingTo: url)
        defer { bestEffort("closing a redacted file") { try handle.close() } }
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: data)
    }

    /// What ends an output file that was cut where its writer's limit was (`OutputCapture`).
    private static let cutMark = Data("\n\(GroupRun.truncationMarker)\n".utf8)

    /// `apply`, then `applyForReader`'s second step unless `parsed`, on a file's bytes: the other bytes stay exactly as they are,
    /// invalid UTF-8 included. A marker that spells a value is not redacted again, and a short value is matched as a whole token
    /// (as `apply` does). A file cut at a limit (`cutMark`) may end in the start of a value: that goes too.
    func scrubbed(_ data: Data, parsed: Bool = false) -> Data {
        let markers = lock.withLock { self.markers }.map { Array($0.utf8) }
        var bytes = Array(data), changed = false
        for e in snapshot() {
            let needle = Array(e.needle.utf8)
            var found = RedactionMarkers.places(of: needle, in: bytes) { !e.whole || Self.isWholeToken($0, in: bytes[...]) }
            guard !found.isEmpty else { continue }
            found = RedactionMarkers.outside(markers.flatMap { RedactionMarkers.places(of: $0, in: bytes) }, found) { $0 }
            guard !found.isEmpty else { continue }
            let replacement = Array(e.replacement.utf8)
            var out: [UInt8] = [], at = 0
            out.reserveCapacity(bytes.count)
            for r in found { out += bytes[at..<r.lowerBound]; out += replacement; at = r.upperBound }
            bytes = out + bytes[at...]
            changed = true
        }
        let applied = changed ? Data(bytes) : data
        guard !parsed, !holdsNoValue else { return applied }
        let gate = readerGate(), out = gate.withholdingEncoded(applied)
        guard out.count > Self.cutMark.count, out.suffix(Self.cutMark.count) == Self.cutMark else { return out }
        let text = String(decoding: out.prefix(out.count - Self.cutMark.count), as: UTF8.self), kept = gate.withholdingCutValue(text)
        return kept.hasSameScalars(as: text) ? out : Data(kept.utf8) + Self.cutMark
    }

    /// Whether the bytes on either side of `range` leave it a whole token.
    private static func isWholeToken(_ range: Range<Int>, in bytes: ArraySlice<UInt8>) -> Bool {
        !(scalarBefore(bytes, range.lowerBound).map(isWordScalar) ?? false) && !(scalarAt(bytes, range.upperBound).map(isWordScalar) ?? false)
    }

    /// The raw value, its percent-encoded form (RFC 3986 unreserved characters stay), and its JSON-string forms. Throws when
    /// a JSON form cannot be made, so a load that cannot build every form of a value refuses instead of redacting fewer
    /// (S4 fix round 1): the vault's load (`install`). Callers that cannot throw use `scanForms(of:)`.
    static func forms(of value: String) throws -> [String] {
        var out = [value]
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        if let p = value.addingPercentEncoding(withAllowedCharacters: unreserved) { out.append(p) }
        for options in [JSONEncoder.OutputFormatting(), .withoutEscapingSlashes] {
            let encoder = JSONEncoder()
            encoder.outputFormatting = options
            let text = String(decoding: try encoder.encode(value), as: UTF8.self)
            if text.count >= 2 { out.append(String(text.dropFirst().dropLast())) }
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }
    }

    /// `forms(of:)` for the scanners that cannot throw (leak scans, display redaction, the canary matcher). A `String` always
    /// encodes as a JSON string fragment (every supported Foundation allows top-level fragments), so this never traps in
    /// practice; if it ever did, it traps rather than scan or redact with fewer forms (never fail open). The vault's load
    /// (`install`) uses the throwing `forms(of:)` and refuses.
    static func scanForms(of value: String) -> [String] {
        try! forms(of: value)
    }
}

// MARK: Leak patterns

public enum SecretScan {
    public static let patterns: [(label: String, ere: String)] = [
        ("aws-key", "AKIA[0-9A-Z]{16}"),
        ("private-key", "-----BEGIN [A-Z ]*PRIVATE KEY-----"),
        ("github-token", "gh[pousr]_[A-Za-z0-9]{36,}"),
        ("github-pat", "github_pat_[A-Za-z0-9_]{60,}"),
        ("slack-token", "xox[abprs]-[A-Za-z0-9-]{10,}"),
        ("openai-style", "sk-[A-Za-z0-9_-]{20,}"),
        ("stripe-live", "sk_live_[A-Za-z0-9]{20,}"),
        ("google-api", "AIza[0-9A-Za-z_-]{35}"),
    ]

    /// Every pattern, compiled (static patterns: one that does not compile is a programming error, never a pattern silently
    /// left out of the scan).
    static let compiled: [(label: String, regex: NSRegularExpression)] = patterns.map { p in
        (p.label, try! NSRegularExpression(pattern: p.ere))
    }

    private static let hunkHeader = try! NSRegularExpression(pattern: #"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@"#)

    private static let commitMarker = try! NSRegularExpression(pattern: #"^commit ([0-9a-f]{40,64})$"#)

    /// One finding: what matched (`what`: the rule or `known secret NAME`), where (`place`: a path, `a file name`, `a commit
    /// message`), and the text shown (which may also name the commit and the line). Findings are the same finding when
    /// `what` and `place` agree (`key`), whichever commit or scan reported them first.
    struct Finding: Equatable {
        var what: String
        var place: String
        var text: String
        var key: String { "\(what)|\(place)" }
    }

    /// What the added lines of a unified diff (or of `git log -p` output, where `commit <hash>` lines name each commit)
    /// leak, as short text naming the rule (or the secret's name) and where. A finding never contains the matched text.
    /// Context and removed lines are not scanned; the `+++ b/path` header sets the path and the path itself is scanned (a
    /// file named after a secret is a finding); a line is told apart from a header by counting the lines each hunk
    /// declares, so an added line that happens to start with `++` is still scanned. Content git could not show as text
    /// (`Binary files … differ`, `GIT binary patch`) cannot be scanned and is a finding of its own (fail closed).
    ///
    /// The diff is parsed on BYTES (4-wire fix round 2, N2): lines split on `\n` only, one trailing `\r` is stripped (a CRLF
    /// line is its own line), and every prefix test is on the first byte(s), so a combining mark after the `+` (`+\u{200D}…`)
    /// cannot merge with the marker into one Character and hide the line. The rest of a line is decoded lossily for the
    /// patterns; known values are matched on the bytes. A (rule, place) pair is reported once.
    ///
    /// Known values shorter than `Redactor.minLength` are skipped, and each is matched raw, percent-encoded and
    /// JSON-escaped, and (Plan O gate fix round 2) in any form the text decodes to (`EncodedValueFinder`): on each added line,
    /// name and message, and over each run of added lines together, for a value written across lines.
    public static func findings(diff: String, knownValues: [(String, String)]) -> [String] {
        scan(diff: diff, known: knownForms(knownValues)).map(\.text)
    }

    /// `whole` (final wave B4 item 7): a protected short value, matched as a whole token.
    struct KnownForms {
        var values: [(name: String, forms: [[UInt8]], whole: Bool)]
        var finder: EncodedValueFinder
    }

    static func knownForms(_ knownValues: [(String, String)]) -> KnownForms {
        KnownForms(values: knownValues.filter { Redactor.gates($0.1) }
                       .map { ($0.0, Redactor.scanForms(of: $0.1).map { Array($0.utf8) }, $0.1.count < Redactor.minLength) },
                   finder: EncodedValueFinder(knownValues: knownValues.map { (name: $0.0, value: $0.1) }))
    }

    static func scan(diff: String, known: KnownForms) -> [Finding] {
        var out: [Finding] = []
        var seen = Set<String>()
        var commit: String?
        var path: ArraySlice<UInt8> = ArraySlice("?".utf8)
        var lineNumber = 0
        var oldLeft = 0, newLeft = 0
        var previous: ArraySlice<UInt8> = []

        func report(_ what: String, where place: String? = nil, line: Bool = true) {
            let where_ = place ?? safePath(path, known: known)
            var detail: [String] = []
            if let commit { detail.append("commit \(commit.prefix(7))") }
            if line { detail.append("added line \(lineNumber)") }
            let f = Finding(what: what, place: where_, text: "\(what) in \(where_)" + (detail.isEmpty ? "" : " (\(detail.joined(separator: ", ")))"))
            if seen.insert(f.key).inserted { out.append(f) }
        }
        // The added lines in a row, and the values already reported on one of them.
        var run: [UInt8] = [], runLines = 0, inRun = Set<String>()
        func scanAdded(_ added: ArraySlice<UInt8>) {
            for hit in matches(added, known: known) { report(hit); inRun.insert(hit) }
            run += added
            run.append(0x0A)
            runLines += 1
        }
        /// Reports, at the run's last line, a value no single line of it holds.
        func endRun() {
            defer { run.removeAll(keepingCapacity: true); runLines = 0; inRun = [] }
            guard runLines > 1 else { return }
            for name in known.finder.names(in: String(decoding: run, as: UTF8.self)) where !inRun.contains("known secret \(name)") {
                report("known secret \(name)")
            }
        }

        let bytes = Array(diff.utf8)
        for raw in bytes.split(separator: 0x0A, omittingEmptySubsequences: false) {
            let line = raw.last == 0x0D ? raw.dropLast() : raw
            defer { previous = line }
            let first = line.first
            if first != 0x2B { endRun() }   // before the line changes the path or the commit
            if oldLeft > 0 || newLeft > 0 {
                switch first {
                case 0x2B: newLeft -= 1; lineNumber += 1; scanAdded(line.dropFirst())   // "+"
                case 0x2D: oldLeft -= 1                                                   // "-"
                case 0x20: oldLeft -= 1; newLeft -= 1; lineNumber += 1                    // " "
                case 0x5C: break                                                          // "\ No newline at end of file"
                default: oldLeft = 0; newLeft = 0   // a truncated hunk: fall back to the bare-fragment rule below
                }
                if oldLeft > 0 || newLeft > 0 { continue }
                if first == 0x2B || first == 0x2D || first == 0x20 || first == 0x5C { continue }
            }
            if line.starts(with: "commit ".utf8) {
                let text = String(decoding: line, as: UTF8.self)
                if let m = commitMarker.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let r = Range(m.range(at: 1), in: text) {
                    commit = String(text[r]); path = ArraySlice("?".utf8); lineNumber = 0
                    continue
                }
            }
            if line.starts(with: "@@".utf8) {
                let text = String(decoding: line, as: UTF8.self)
                if let m = hunkHeader.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) {
                    func number(_ i: Int, default d: Int) -> Int {
                        Range(m.range(at: i), in: text).flatMap { Int(text[$0]) } ?? d
                    }
                    oldLeft = number(2, default: 1); newLeft = number(4, default: 1)
                    lineNumber = number(3, default: 1) - 1
                    continue
                }
            }
            if line.starts(with: "diff --git ".utf8) {
                // The file's names, from the header (`diff --git a/x b/x`): scanned even when the file has no text hunk
                // (an empty file, a mode change, a deletion). The whole header is matched as it stands, then the new name
                // (C-unquoted when git quoted it) is matched and becomes the path (4-wire fix round 3, R3).
                let halves = line.dropFirst("diff --git ".utf8.count)
                for hit in matches(halves, known: known) { report(hit, where: "a file name", line: false) }
                path = headerNewName(halves) ?? halves
                for hit in matches(path, known: known) { report(hit, where: "a file name", line: false) }
                continue
            }
            if line.starts(with: "+++ ".utf8) && previous.starts(with: "--- ".utf8) {
                var p = line.dropFirst(4)
                for hit in matches(p, known: known) { report(hit, where: "a file name", line: false) }
                if p.first == 0x22, let (unquoted, end) = cUnquote(p, from: p.startIndex), end == p.endIndex { p = unquoted[...] }
                if p.starts(with: "b/".utf8) { p = p.dropFirst(2) }
                path = p
                if !p.elementsEqual("/dev/null".utf8) { for hit in matches(p, known: known) { report(hit, where: "a file name", line: false) } }
                continue
            }
            if line.starts(with: "Binary files ".utf8) && line.reversed().starts(with: " differ".utf8.reversed())
                || line.elementsEqual("GIT binary patch".utf8) {
                report("unscannable binary content", line: false)
                continue
            }
            // Outside a counted hunk (a bare fragment): every `+` line is an added line.
            if first == 0x2B { lineNumber += 1; scanAdded(line.dropFirst()) }
        }
        endRun()
        return out
    }

    /// What commit objects leak beyond their patches (`GitWorkspace.scanMessages` output, `git log --pretty=raw`: a
    /// `commit <hash>` line, then every header of the object as stored — tree, parents, author, committer, and any extra
    /// header such as `gpgsig`, `mergetag` or a crafted one (4-wire fix round 3, R4) — then the message, indented by four
    /// spaces, which are taken off). Each commit's record is matched as a whole (a known value spanning lines is found
    /// too); findings name the commit, never the text.
    static func messageFindings(log: String, known: KnownForms) -> [Finding] {
        var out: [Finding] = []
        var seen = Set<String>()
        var commit: String?
        var record: [UInt8] = []
        func flush() {
            defer { record.removeAll(keepingCapacity: true) }
            guard !record.isEmpty else { return }
            for hit in matches(record[...], known: known) {
                let place = "a commit message or header"
                let f = Finding(what: hit, place: place, text: "\(hit) in \(place)" + (commit.map { " (commit \($0.prefix(7)))" } ?? ""))
                if seen.insert(f.key).inserted { out.append(f) }
            }
        }
        for raw in Array(log.utf8).split(separator: 0x0A, omittingEmptySubsequences: false) {
            let line = raw.last == 0x0D ? raw.dropLast() : raw
            if line.starts(with: "commit ".utf8) {
                let text = String(decoding: line, as: UTF8.self)
                if let m = commitMarker.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let r = Range(m.range(at: 1), in: text) {
                    flush()
                    commit = String(text[r])
                    continue
                }
            }
            record.append(contentsOf: line.starts(with: "    ".utf8) ? line.dropFirst(4) : line); record.append(0x0A)
        }
        flush()
        return out
    }

    /// The rules and known secrets the bytes match: patterns on the lossy decoding, known values on the bytes themselves.
    private static func matches(_ bytes: ArraySlice<UInt8>, known: KnownForms) -> [String] {
        let text = String(decoding: bytes, as: UTF8.self)
        var hits: [String] = []
        for p in compiled where p.regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil { hits.append(p.label) }
        for k in known.values where k.forms.contains(where: { k.whole ? Redactor.holdsWholeToken($0, in: bytes) : lastIndex(of: $0, in: bytes) != nil }) {
            hits.append("known secret \(k.name)")
        }
        for name in known.finder.names(in: text) where !hits.contains("known secret \(name)") { hits.append("known secret \(name)") }
        return hits
    }

    /// The new file's name (without `b/`) from a `diff --git` header remainder (`a/<old> b/<new>`): git C-quotes a name with
    /// a tab, a newline, `"`, `\` or a control character (`"b/…"`); with renames off both names are the same, which settles
    /// a path that itself contains ` b/`. Nil when the header cannot be read (the caller then uses the remainder as it is).
    static func headerNewName(_ halves: ArraySlice<UInt8>) -> ArraySlice<UInt8>? {
        func stripB(_ name: ArraySlice<UInt8>) -> ArraySlice<UInt8> { name.starts(with: "b/".utf8) ? name.dropFirst(2) : name }
        if halves.first == 0x22 {
            // `"a/…" "b/…"` or `"a/…" b/…`
            guard let (_, end) = cUnquote(halves, from: halves.startIndex), end < halves.endIndex, halves[end] == 0x20 else { return nil }
            let second = halves[(end + 1)...]
            if second.first == 0x22 {
                guard let (b, bEnd) = cUnquote(second, from: second.startIndex), bEnd == second.endIndex else { return nil }
                return stripB(b[...])
            }
            return stripB(second)
        }
        if halves.last == 0x22 {
            // `a/… "b/…"`: the quoted token that ends exactly at the end.
            var i = halves.startIndex
            while let at = halves[i...].firstIndex(of: 0x22) {
                if at > halves.startIndex, halves[at - 1] == 0x20, let (b, end) = cUnquote(halves, from: at), end == halves.endIndex {
                    return stripB(b[...])
                }
                i = at + 1
            }
            return nil
        }
        // Unquoted: `a/P b/P`, the same P twice (renames are off), whatever P contains.
        let n = halves.count
        if n >= 5, (n - 5) % 2 == 0, halves.starts(with: "a/".utf8) {
            let p = (n - 5) / 2, s = halves.startIndex
            let a = halves[(s + 2)..<(s + 2 + p)], sep = halves[(s + 2 + p)..<(s + 5 + p)], b = halves[(s + 5 + p)...]
            if sep.elementsEqual(" b/".utf8), a.elementsEqual(b) { return b }
        }
        if let at = lastIndex(of: Array(" b/".utf8), in: halves) { return halves[(at + 3)...] }
        return nil
    }

    /// Git's C-quoted string starting at `start` (a `"`): its bytes and the index just after the closing quote.
    static func cUnquote(_ bytes: ArraySlice<UInt8>, from start: Int) -> ([UInt8], Int)? {
        guard start < bytes.endIndex, bytes[start] == 0x22 else { return nil }
        var out: [UInt8] = []
        var i = start + 1
        while i < bytes.endIndex {
            let c = bytes[i]
            if c == 0x22 { return (out, i + 1) }
            if c == 0x5C {
                guard i + 1 < bytes.endIndex else { return nil }
                let e = bytes[i + 1]
                switch e {
                case UInt8(ascii: "a"): out.append(0x07); i += 2
                case UInt8(ascii: "b"): out.append(0x08); i += 2
                case UInt8(ascii: "t"): out.append(0x09); i += 2
                case UInt8(ascii: "n"): out.append(0x0A); i += 2
                case UInt8(ascii: "v"): out.append(0x0B); i += 2
                case UInt8(ascii: "f"): out.append(0x0C); i += 2
                case UInt8(ascii: "r"): out.append(0x0D); i += 2
                case UInt8(ascii: "0")...UInt8(ascii: "3"):
                    guard i + 3 < bytes.endIndex else { return nil }
                    let digits = bytes[(i + 1)...(i + 3)]
                    guard digits.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "7")).contains($0) }) else { return nil }
                    out.append(digits.reduce(0) { $0 &* 8 &+ ($1 - UInt8(ascii: "0")) }); i += 4
                default: out.append(e); i += 2   // \" and \\
                }
                continue
            }
            out.append(c); i += 1
        }
        return nil
    }

    /// Where `needle` last occurs in `hay` (an index of `hay`), or nil.
    private static func lastIndex(of needle: [UInt8], in hay: ArraySlice<UInt8>) -> Int? {
        guard let head = needle.first, needle.count <= hay.count else { return nil }
        var i = hay.endIndex - needle.count
        while i >= hay.startIndex {
            if hay[i] == head, hay[i..<(i + needle.count)].elementsEqual(needle) { return i }
            i -= 1
        }
        return nil
    }

    /// What the change `base..head` leaks, read through 3a's hardened git helper (`GitWorkspace.scanLog`/`scanDiff`/
    /// `scanMessages`: the engine's own git dir and config, never the worktree's `.git` file): every commit's added lines,
    /// the endpoint diff, and every commit's message and author/committer fields. A finding is reported once per (rule,
    /// place), whichever scan saw it first. Output git cut short at the capture limit cannot be scanned and is itself a
    /// finding (fail closed). Findings never carry a value.
    public static func check(git: GitWorkspace, base: String, head: String, knownValues: [(String, String)]) throws -> [String] {
        try checkFindings(git: git, base: base, head: head, knownValues: knownValues).map(\.text)
    }

    /// `check`'s findings with where each is (`Finding.place`: a path, `a commit message`, ...), for a refusal that lists the
    /// places (Plan X8's pre-push scan). A change too large to scan is one finding whose place is `the whole change`.
    static func checkFindings(git: GitWorkspace, base: String, head: String, knownValues: [(String, String)]) throws -> [Finding] {
        let known = knownForms(knownValues)
        // Every commit's added lines (a value committed and deleted later is in main's history all the same), then the
        // endpoint diff (content an evil merge introduces shows in no single commit's patch), then the messages (they land
        // in main's history with the commits).
        let log = try git.scanLog(base: base, head: head)
        let diff = try git.scanDiff(base: base, head: head)
        let messages = try git.scanMessages(base: base, head: head)
        var seen = Set<String>()
        var out: [Finding] = []
        for f in scan(diff: log.text, known: known) + scan(diff: diff.text, known: known) + messageFindings(log: messages.text, known: known)
        where seen.insert(f.key).inserted { out.append(f) }
        if log.cut || diff.cut || messages.cut {
            out.append(Finding(what: "too large", place: "the whole change",
                               text: "the change is too large to scan for secrets (more than \(diff.limitMB) MB of diff)"))
        }
        return out
    }

    /// The file path for a finding, unless the path itself holds a secret.
    private static func safePath(_ path: ArraySlice<UInt8>, known: KnownForms) -> String {
        if !matches(path, known: known).isEmpty { return "(path withheld)" }
        return String(decoding: path, as: UTF8.self)
    }
}
