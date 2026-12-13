import Foundation

/// The helper protocol (Plan S Task S8, spec §6.4.3): `brahma-helper <op>` reads one JSON `HelperRequest` on stdin (at most
/// 64 KiB) and writes one JSON `HelperResponse` on stdout (at most 256 KiB); bulk output goes under `<callDir>/out/`, listed
/// with size and SHA-256. Both sides decode strictly: every field required, unknown keys refused (each type's
/// `init(from:)` checks its key set), strings bounded. The binaries ship together, so a version mismatch on either side is a
/// refusal (a broken install), never a guess.
public enum HelperProtocol {
    public static let version = 1
}

/// One helper call's request.
public struct HelperRequest<Args: Codable & Sendable>: Codable, Sendable {
    public let v: Int
    public let op: HelperOp
    /// The call dir, an engine-made absolute path (the helper's working directory).
    public let callDir: String
    /// S8 fix round 1 (M5): the engine's git (`ToolPaths.git`) for a worktree op, put here by `HelperClient` (never by an op's
    /// args, so no args type can name another or leave it out); `null` for every other op. Always present on the wire.
    public let git: String?
    public let args: Args

    public init(op: HelperOp, callDir: String, git: String? = nil, args: Args) {
        self.init(v: HelperProtocol.version, op: op, callDir: callDir, git: git, args: args)
    }

    init(v: Int, op: HelperOp, callDir: String, git: String? = nil, args: Args) {
        self.v = v; self.op = op; self.callDir = callDir; self.git = git; self.args = args
    }

    public init(from decoder: any Decoder) throws {
        let c = try HelperStrict.container(decoder, keys: ["v", "op", "callDir", "git", "args"], type: "request")
        v = try c.decode(Int.self, forKey: HelperKey("v"))
        op = try c.decode(HelperOp.self, forKey: HelperKey("op"))
        callDir = try HelperStrict.string(c, "callDir", max: HelperLimits.pathBytes)
        git = try c.decodeNil(forKey: HelperKey("git")) ? nil : HelperStrict.string(c, "git", max: HelperLimits.pathBytes)
        args = try c.decode(Args.self, forKey: HelperKey("args"))
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: HelperKey.self)
        try c.encode(v, forKey: HelperKey("v")); try c.encode(op, forKey: HelperKey("op"))
        try c.encode(callDir, forKey: HelperKey("callDir"))
        if let git { try c.encode(git, forKey: HelperKey("git")) } else { try c.encodeNil(forKey: HelperKey("git")) }
        try c.encode(args, forKey: HelperKey("args"))
    }
}

/// An op's own refusal (spec §6.4.7): the caller maps it to its existing refusal text, never to an empty or "ok" result.
public struct HelperRefusal: Codable, Sendable, Equatable, CustomStringConvertible {
    public let code: String
    public let detail: String

    public init(code: String, detail: String) {
        self.code = String(code.prefix(64)); self.detail = String(detail.prefix(HelperLimits.detailBytes / 4))
    }

    /// As the engine reads a helper's refusal (S8 fix round 1, M7): the detail is made one bounded line
    /// (`HelperStrict.oneLine`: no control, format or separator character, at most `detailShown` characters), and a code the
    /// engine does not know (`known`) becomes `unrecognized`, so a helper's text never reaches a code a caller shows or maps.
    public init(from decoder: any Decoder) throws {
        let c = try HelperStrict.container(decoder, keys: ["code", "detail"], type: "refusal")
        let raw = try HelperStrict.string(c, "code", max: 64)
        code = Self.known.contains(raw) ? raw : Self.unrecognized
        detail = HelperStrict.oneLine(try HelperStrict.string(c, "detail", max: HelperLimits.detailBytes), max: Self.detailShown)
    }

    /// The most characters of a decoded refusal's detail that are kept.
    public static let detailShown = 400

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: HelperKey.self)
        try c.encode(code, forKey: HelperKey("code")); try c.encode(detail, forKey: HelperKey("detail"))
    }

    public var description: String { "\(code): \(detail)" }

    /// The op is declared but not implemented yet (S8 implements `selftest`; S9–S12, S9b, S10b the rest).
    public static let notImplemented = "notImplemented"
    /// The request (or argv) is not a well-formed request of this op.
    public static let badRequest = "badRequest"
    /// The other side speaks another protocol version.
    public static let badVersion = "badVersion"
    /// The request is over `HelperLimits.requestBytes`.
    public static let tooLarge = "tooLarge"
    /// A path in the request is not an engine-computed absolute path or a validated relative one.
    public static let badPath = "badPath"
    /// The op's response would be over `HelperLimits.responseBytes`.
    public static let responseTooLarge = "responseTooLarge"
    /// The request names a git that is not the engine's (`ToolPaths.gitCandidates`, Ruling S5-3).
    public static let badGit = "badGit"
    /// `SandboxPolicyFactory.decide` refused the call (a place outside the subjects' reach, the wrong places).
    public static let policy = "policy"
    /// The helper could not set its own rlimits (`HelperServer.setLimits`).
    public static let limits = "limits"
    /// What a decoded refusal's code becomes when it is none of `known` (M7).
    public static let unrecognized = "unrecognized"
    /// S10: a worktree op's tree or git common dir is not a real directory at its place (a link swapped in, gone).
    public static let notInPlace = "notInPlace"
    /// S10: a worktree diff over its caps (changed paths, untracked entries, bytes, git output); detail `"<files> <bytes>"`.
    public static let tooManyChanges = "tooManyChanges"
    /// S10: a git step of a worktree op failed.
    public static let gitFailed = "gitFailed"
    /// S10: a worktree op's git ran out of its time budget.
    public static let timedOut = "timedOut"
    /// S10 fix round 1, Ruling S10-R4: a changed tracked path is a Git LFS file (`filter=lfs`); the helper runs no filter, so
    /// its bytes would only ever compare against its pointer. Refused, never reported as modified.
    public static let lfsUnsupported = "lfsUnsupported"
    /// Every code a helper may send. S9–S12, S9b and S10b add their ops' codes here as they implement them.
    public static let known: Set<String> = Set<String>([notImplemented, badRequest, badVersion, tooLarge, badPath, responseTooLarge, badGit,
                                            policy, limits, notInPlace, tooManyChanges, gitFailed, timedOut, lfsUnsupported,
                                            // S12: `extractText`'s archive refusals (each one of C2a's texts in the engine).
                                            ExtractTextOp.expands, ExtractTextOp.unsafe, ExtractTextOp.unreadable, ExtractTextOp.tooLong])
        // S11: `stageCopy`'s refusals (each one of 4a's texts in the engine).
        .union(StageCopyOp.codes)
}

/// An op's result or its refusal.
public enum HelperResult<R: Codable & Sendable>: Codable, Sendable {
    case ok(R)
    case refused(HelperRefusal)

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: HelperKey.self)
        let keys = Set(c.allKeys.map(\.stringValue))
        if keys == ["ok"] {
            self = .ok(try c.decode(R.self, forKey: HelperKey("ok")))
        } else if keys == ["refused"] {
            self = .refused(try c.decode(HelperRefusal.self, forKey: HelperKey("refused")))
        } else {
            throw HelperStrict.corrupt(decoder, "a result is exactly one of ok or refused, not \(keys.sorted())")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: HelperKey.self)
        switch self {
        case .ok(let r): try c.encode(r, forKey: HelperKey("ok"))
        case .refused(let r): try c.encode(r, forKey: HelperKey("refused"))
        }
    }
}

/// A file the helper wrote under `<callDir>/out/`: one `SafeFS.components`-valid name (a relative path for `stageCopy`
/// folders), its size and its SHA-256 (lowercase hex). The engine reads it only after a clean sweep, through `EngineFiles`,
/// and only when it is regular, single-link and matches both.
public struct HelperOutFile: Codable, Sendable, Equatable, Hashable {
    public let name: String
    public let size: Int
    public let sha256: String

    public init(name: String, size: Int, sha256: String) { self.name = name; self.size = size; self.sha256 = sha256 }

    public init(from decoder: any Decoder) throws {
        let c = try HelperStrict.container(decoder, keys: ["name", "size", "sha256"], type: "out file")
        name = try HelperStrict.string(c, "name", max: HelperLimits.pathBytes)
        size = try c.decode(Int.self, forKey: HelperKey("size"))
        sha256 = try HelperStrict.string(c, "sha256", max: 64)
        guard size >= 0, sha256.count == 64, sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
            throw HelperStrict.corrupt(decoder, "an out file needs a size of 0 or more and a lowercase hex SHA-256")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: HelperKey.self)
        try c.encode(name, forKey: HelperKey("name")); try c.encode(size, forKey: HelperKey("size"))
        try c.encode(sha256, forKey: HelperKey("sha256"))
    }
}

/// One helper call's response: the result (or refusal) and the files it wrote under `out/`.
public struct HelperResponse<R: Codable & Sendable>: Codable, Sendable {
    public let v: Int
    public let result: HelperResult<R>
    public let files: [HelperOutFile]

    public init(result: HelperResult<R>, files: [HelperOutFile] = []) {
        self.v = HelperProtocol.version; self.result = result; self.files = files
    }

    public init(from decoder: any Decoder) throws {
        let c = try HelperStrict.container(decoder, keys: ["v", "result", "files"], type: "response")
        v = try c.decode(Int.self, forKey: HelperKey("v"))
        result = try c.decode(HelperResult<R>.self, forKey: HelperKey("result"))
        files = try c.decode([HelperOutFile].self, forKey: HelperKey("files"))
        guard files.count <= HelperLimits.maxFiles else { throw HelperStrict.corrupt(decoder, "more than \(HelperLimits.maxFiles) out files") }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: HelperKey.self)
        try c.encode(v, forKey: HelperKey("v")); try c.encode(result, forKey: HelperKey("result")); try c.encode(files, forKey: HelperKey("files"))
    }

    /// Only `v` (any other key ignored): read first, so a response of another version is a version refusal whatever its shape.
    private struct VersionOnly: Decodable { let v: Int }

    /// A response as the engine reads it: at most `HelperLimits.responseBytes`, its version first (another version is a
    /// `badVersion` refusal, spec §6.4.3), then strictly. Throws when it is no response.
    public static func decode(_ data: Data) throws -> HelperResponse<R> {
        guard data.count <= HelperLimits.responseBytes else {
            throw HelperError.failed("the helper's response is over \(HelperLimits.responseBytes) bytes")
        }
        let version = try JSONDecoder().decode(VersionOnly.self, from: data).v
        guard version == HelperProtocol.version else {
            return HelperResponse(result: .refused(HelperRefusal(code: HelperRefusal.badVersion,
                                                                 detail: "the helper speaks protocol \(version), the engine \(HelperProtocol.version)")))
        }
        return try JSONDecoder().decode(HelperResponse<R>.self, from: data)
    }
}

/// What a helper call came to, as the caller sees it (spec §6.4.7). Each caller maps every case to its existing user-facing
/// text; none is ever "no changes", "ok" or an empty result.
public enum HelperError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The helper cannot be used now: an unverified binary, no Seatbelt, the emergency stop, a stop that cannot be read.
    case unavailable(String)
    /// No slot in the pool within its wait (`HelperPool.maxWait`).
    case busy
    /// The op's own refusal, or the policy's.
    case refused(HelperRefusal)
    /// The helper misbehaved or the run could not be accounted for: a bad exit, a garbage or oversized response, an `out/`
    /// file that does not match, a straggler that could not be killed.
    case failed(String)
    /// It ran past its time.
    case timedOut

    public var description: String {
        switch self {
        case .unavailable(let why): "unavailable (helper: \(why))"
        case .busy: "unavailable (helper: busy)"
        case .refused(let r): "refused (helper: \(r))"
        case .failed(let why): "failed (helper: \(why))"
        case .timedOut: "failed (helper: timed out)"
        }
    }
}

/// The result and listed files of a call, as a transport hands them to the client (before the client verifies the files).
public struct HelperTransportReply<R: Sendable>: Sendable {
    public let result: R
    public let files: [HelperOutFile]
    public init(result: R, files: [HelperOutFile]) { self.result = result; self.files = files }
}

/// The helper's whole environment (spec §6.4.5 step 6): nothing inherited.
public enum HelperEnv {
    public static func make(callDir: String) -> [String: String] {
        ["PATH": "/usr/bin:/bin", "HOME": callDir + "/home", "TMPDIR": callDir + "/tmp", "LC_ALL": "C"]
    }
}

/// The wire format both ways, shared by the live transport and the in-process one (tests).
public enum HelperWire {
    /// The request bytes; one over `HelperLimits.requestBytes` is refused before anything starts.
    public static func request<A: Codable & Sendable>(_ op: HelperOp, args: A, git: String?, callDir: URL) throws(HelperError) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data: Data
        do { data = try encoder.encode(HelperRequest(op: op, callDir: callDir.path, git: git, args: args)) } catch {
            throw .failed("the request could not be encoded: \(error)")
        }
        guard data.count <= HelperLimits.requestBytes else { throw .failed("the request is over \(HelperLimits.requestBytes) bytes") }
        return data
    }

    /// The reply in `data`: the op's result and listed files, or its refusal thrown; anything that is no response fails.
    public static func reply<R: Codable & Sendable>(_ data: Data) throws(HelperError) -> HelperTransportReply<R> {
        let response: HelperResponse<R>
        do { response = try HelperResponse<R>.decode(data) } catch let e as HelperError { throw e } catch {
            throw .failed("the helper's response could not be read: \(HelperStrict.oneLine("\(error)"))")
        }
        switch response.result {
        case .ok(let r): return HelperTransportReply(result: r, files: response.files)
        case .refused(let r): throw .refused(r)
        }
    }
}

/// Any JSON value: the args of an op this helper does not implement yet (its envelope is still checked), and tests.
public indirect enum HelperOpaque: Codable, Sendable, Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([HelperOpaque])
    case object([String: HelperOpaque])

    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null; return }
        var problems: [any Error] = []
        do { self = .bool(try c.decode(Bool.self)); return } catch { problems.append(error) }
        do { self = .number(try c.decode(Double.self)); return } catch { problems.append(error) }
        do { self = .string(try c.decode(String.self)); return } catch { problems.append(error) }
        do { self = .array(try c.decode([HelperOpaque].self)); return } catch { problems.append(error) }
        do { self = .object(try c.decode([String: HelperOpaque].self)); return } catch { problems.append(error) }
        throw HelperStrict.corrupt(decoder, "not a JSON value (\(problems.count) shapes tried)")
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n): try c.encode(n)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }
}

/// A coding key by name.
struct HelperKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }
    init(_ name: String) { stringValue = name }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

/// Strict decoding: exact key sets, bounded strings.
enum HelperStrict {
    /// The keyed container of `decoder`, refused unless its keys are exactly `keys`.
    static func container(_ decoder: any Decoder, keys: Set<String>, type: String) throws -> KeyedDecodingContainer<HelperKey> {
        let c = try decoder.container(keyedBy: HelperKey.self)
        let found = Set(c.allKeys.map(\.stringValue))
        guard found == keys else { throw corrupt(decoder, "a \(type) has exactly the keys \(keys.sorted()), not \(found.sorted())") }
        return c
    }

    /// The string at `key`, at most `max` UTF-8 bytes.
    static func string(_ c: KeyedDecodingContainer<HelperKey>, _ key: String, max: Int) throws -> String {
        let s = try c.decode(String.self, forKey: HelperKey(key))
        guard s.utf8.count <= max else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath + [HelperKey(key)], debugDescription: "longer than \(max) bytes"))
        }
        return s
    }

    static func corrupt(_ decoder: any Decoder, _ why: String) -> DecodingError {
        .dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: why))
    }

    /// `text` on one line, at most `max` characters (for refusal details and the log): every control character, and since
    /// S8 fix round 1 (M7) every format character (bidi overrides and isolates, zero-width marks) and line or paragraph
    /// separator, becomes a space.
    static func oneLine(_ text: String, max: Int = 400) -> String {
        String(String(text.unicodeScalars.map { scalar -> Character in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: return " "
            default: return Character(scalar)
            }
        }).prefix(max))
    }
}
