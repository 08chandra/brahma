import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// An engine-only credential (Ruling X8-17), held for one operation. Opaque: not `Codable`; `description`, `debugDescription`
/// and its mirror never show the value; the only way out is `withPipe`, which writes it once into a pipe whose read end the
/// caller hands to one child (the push's credential helper reads it there). It is built from the secret store at the moment of
/// use (`load`), never from this process's environment.
public final class TokenHandle: @unchecked Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    /// Immutable after init.
    private let bytes: [UInt8]

    /// Nil for a value the credential protocol cannot carry: empty, longer than 4096 bytes, or holding a newline, a NUL or any
    /// other control character.
    init?(value: String) {
        let bytes = Array(value.utf8)
        guard !bytes.isEmpty, bytes.count <= 4096, bytes.allSatisfy({ $0 >= 0x20 && $0 != 0x7F }) else { return nil }
        self.bytes = bytes
    }

    public var description: String { "TokenHandle(…)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .class) }

    /// Reads an engine-only secret of the company (`SecretName.engineOnly`) from the vault without prompting. Refused when the
    /// name is not engine-only, when its metadata row is missing or marks it a test key (a test key may have been put in an
    /// agent's environment), and when the vault has no usable value.
    public static func load(companyId: String, name: String, store: Store, vault: any SecretVault) throws -> TokenHandle {
        guard SecretName.engineOnly.contains(name) else { throw SecretError.notInjectable }
        guard let meta = try store.secrets(companyId: companyId).first(where: { $0.name == name }) else { throw SecretError.notFound }
        guard !meta.isTest else { throw SecretError.engineOnly }
        guard let value = try vault.nonInteractive().value(companyId: companyId, name: name) else { throw SecretError.notFound }
        guard let handle = TokenHandle(value: value) else { throw SecretError.vaultFailed("\(name) is not a value an engine credential can carry") }
        return handle
    }

    /// A pipe holding the value and a newline, its write end already closed, so a reader sees the value once and then end of
    /// file. Both ends are close-on-exec: only a child the caller explicitly hands `fd` to gets it. The read end is closed when
    /// `body` returns.
    public func withPipe<T>(_ body: (_ fd: Int32) throws -> T) throws -> T {
        var fds: [Int32] = [-1, -1]
        guard pipe(&fds) == 0 else { throw SecretError.vaultFailed("cannot make the credential pipe (\(String(cString: strerror(errno))))") }
        let (readEnd, writeEnd) = (fds[0], fds[1])
        guard fcntl(readEnd, F_SETFD, FD_CLOEXEC) == 0, fcntl(writeEnd, F_SETFD, FD_CLOEXEC) == 0 else {
            let why = String(cString: strerror(errno))
            close(readEnd); close(writeEnd)
            throw SecretError.vaultFailed("cannot make the credential pipe close-on-exec (\(why))")
        }
        defer { close(readEnd) }
        let line = bytes + [0x0A]
        var written = 0
        let failure: String? = line.withUnsafeBytes { buffer in
            while written < buffer.count {
                let n = write(writeEnd, buffer.baseAddress! + written, buffer.count - written)
                if n < 0 {
                    if errno == EINTR { continue }
                    return String(cString: strerror(errno))
                }
                written += n
            }
            return nil
        }
        close(writeEnd)
        if let failure { throw SecretError.vaultFailed("cannot write the credential pipe (\(failure))") }
        return try body(readEnd)
    }

    /// `text` with every occurrence of the value replaced: for output a child wrote (git's stderr), shown or stored after this.
    /// X8 final wave: also its encoded forms — percent-encoded (either hex case), JSON-escaped, and base64 (standard and
    /// URL-safe, at each of the three alignments it can sit at inside a longer base64 run, e.g. an `Authorization: Basic` value).
    func redact(_ text: String) -> String {
        var out = text
        for form in forms() where !form.isEmpty { out = out.replacingOccurrences(of: form, with: "[redacted token]") }
        // Percent-encoding has many spellings (which bytes are escaped, either hex case): every run of URL characters with an
        // escape in it is decoded, and a run whose decoded text holds the value is redacted whole.
        let value = String(decoding: bytes, as: UTF8.self)
        guard out.contains("%"), let runs = try? NSRegularExpression(pattern: "(?:%[0-9A-Fa-f]{2}|[A-Za-z0-9._~!$&'()*+,;=:@/?-])+") else {
            return out
        }
        let ns = out as NSString
        for m in runs.matches(in: out, range: NSRange(location: 0, length: ns.length)).reversed() {
            let run = ns.substring(with: m.range)
            guard run.contains("%"), let decoded = run.removingPercentEncoding, decoded.contains(value) else { continue }
            out = (out as NSString).replacingCharacters(in: m.range, with: "[redacted token]")
        }
        return out
    }

    /// The value and its encoded forms, longest first (so a longer form is replaced before a shorter one inside it).
    func forms() -> [String] {
        let value = String(decoding: bytes, as: UTF8.self)
        var forms: Set<String> = [value]
        // Percent-encoded: every byte outside the unreserved set, and every byte at all, in either hex case.
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        if let encoded = value.addingPercentEncoding(withAllowedCharacters: unreserved) {
            forms.insert(encoded); forms.insert(Self.lowercasedEscapes(encoded))
        }
        let every = bytes.map { String(format: "%%%02X", $0) }.joined()
        forms.insert(every); forms.insert(every.lowercased())
        // JSON-escaped: `"`, `\`, `/` (as `\/`) and non-ASCII as `\uXXXX`.
        var json = ""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": json += "\\\""
            case "\\": json += "\\\\"
            case "/": json += "\\/"
            default:
                if scalar.value < 0x80 { json.unicodeScalars.append(scalar) } else {
                    for unit in String(scalar).utf16 { json += String(format: "\\u%04x", unit) }
                }
            }
        }
        forms.insert(json); forms.insert(value.replacingOccurrences(of: "/", with: "\\/"))
        // Base64 at each alignment: the characters that depend on the value's bytes alone.
        for k in 0..<3 {
            let encoded = Data(Array(repeating: 0, count: k) + bytes).base64EncodedString()
            let chars = Array(encoded)
            let skip = [0, 2, 3][k]
            let total = k + bytes.count
            // Whole groups are exact; a final partial group's last character mixes with the zero padding.
            let dataChars = (total / 3) * 4 + [0, 1, 2][total % 3]
            guard dataChars - skip >= 16 else { continue }
            let core = String(chars[skip..<dataChars])
            forms.insert(core)
            forms.insert(core.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_"))
        }
        return forms.sorted { $0.count > $1.count }
    }

    private static func lowercasedEscapes(_ s: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: "%[0-9A-F]{2}") else { return s }
        let ns = s as NSString
        var out = s
        for m in regex.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed() {
            out = (out as NSString).replacingCharacters(in: m.range, with: ns.substring(with: m.range).lowercased())
        }
        return out
    }
}
