import Foundation

/// Ruling 90 (Plan X1 Task 19, red team): what the gateway knows about a provider key while it relays one request, so the key
/// never reaches `claude` in any form a provider (hostile, broken or echoing) could put it in.
///
/// - `redact` (upstream error text, before it is relayed or logged) replaces the whole key in each form it is known to take —
///   raw, percent-encoded (every byte, upper or lower hex; or only the non-alphanumerics), JSON `\u`-escaped, base64 and
///   base64url at each of the three byte offsets — with `[redacted]`. Text that still `leaks` after that is withheld whole.
/// - `leaks` looks for any 16-character piece of the raw key, or 24-character piece of its base64 forms, in the text, in the text with
///   JSON escapes undone, and in both with percent-encoding undone (lenient decoders: a malformed escape is kept as it is).
///   A piece is enough: a truncated, wrapped or split copy is still a leak (as `KeyLeakScan` counts it).
/// - `KeyStreamGuard` applies `leaks` to every reply the gateway writes while it holds the key (`GatewayReply.armKeyGuard`):
///   a whole JSON body, and each SSE chunk together with the content text of the events before it, so a key split across
///   events (`text_delta` by `text_delta`) is caught once a piece of it is complete. A body that starts compressed (gzip, zlib
///   or zstd magic: the transport did not decode it) cannot be checked and is withheld (the carry item's decision: unscannable
///   means withheld, never relayed).
struct KeyRedactor: Sendable {
    static let pieceLength = 16
    /// What `redact` returns for text that held the key in a form it could not cut out.
    static let withheld = "[withheld: the provider's text held its key]"

    /// Whole forms, longest first (so a longer form is replaced before a shorter one inside it).
    private let forms: [String]
    /// Pieces of the raw key (`pieceLength`) and of its base64 forms (`base64PieceLength`: 24 characters decide 18 bytes, so a
    /// piece always reaches past a public prefix such as `sk-ant-api03-`).
    private let matchers: [Matcher]

    init(key: String) {
        let bytes = Array(key.utf8)
        var whole: [String] = [key]
        whole.append(bytes.map { String(format: "%%%02X", $0) }.joined())
        whole.append(bytes.map { String(format: "%%%02x", $0) }.joined())
        if let some = key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) { whole.append(some) }
        whole.append(bytes.map { String(format: "\\u%04x", $0) }.joined())
        whole.append(bytes.map { String(format: "\\u%04X", $0) }.joined())
        let b64 = Self.base64Forms(bytes)
        whole += b64
        forms = Array(Set(whole.filter { !$0.isEmpty })).sorted { $0.count != $1.count ? $0.count > $1.count : $0 < $1 }
        matchers = [Matcher(sources: [bytes], length: min(Self.pieceLength, bytes.count)),
                    Matcher(sources: b64.map { Array($0.utf8) }, length: Self.base64PieceLength)].filter { !$0.isEmpty }
    }

    static let base64PieceLength = 24

    /// The part of `base64(<offset bytes> + key)` the key alone decides, for offsets 0, 1 and 2, standard and URL alphabets.
    static func base64Forms(_ key: [UInt8]) -> [String] {
        (0..<3).flatMap { offset -> [String] in
            let encoded = Array((Data(repeating: 0x41, count: offset) + Data(key)).base64EncodedString())
            let head = offset == 0 ? 0 : 4
            let tail = (offset + key.count) % 3 == 0 ? 0 : 4
            guard encoded.count - head - tail >= base64PieceLength else { return [] }
            let standard = String(encoded[head..<(encoded.count - tail)])
            let url = standard.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            return standard == url ? [standard] : [standard, url]
        }
    }

    /// Error text as the gateway may relay or log it: every whole form replaced; withheld whole if a piece is left.
    func redact(_ text: String) -> String {
        var out = text
        for form in forms where out.contains(form) { out = out.replacingOccurrences(of: form, with: "[redacted]") }
        return leaks(Array(out.utf8)) ? Self.withheld : out
    }

    /// Whether `bytes` hold a piece of the key in any form `redact` knows.
    func leaks(_ bytes: [UInt8]) -> Bool {
        guard !matchers.isEmpty else { return false }
        let unescaped = Self.jsonUnescaped(bytes)
        for view in [bytes, unescaped, Self.percentDecoded(bytes), Self.percentDecoded(unescaped)]
        where matchers.contains(where: { $0.matches(view) }) { return true }
        return false
    }

    /// Whether a body starts with a compression format's magic bytes (gzip, zlib, zstd): bytes the gateway cannot check.
    static func isCompressed(_ bytes: some Collection<UInt8>) -> Bool {
        let head = Array(bytes.prefix(4))
        if head.starts(with: [0x1f, 0x8b]) { return true }
        if head.starts(with: [0x28, 0xb5, 0x2f, 0xfd]) { return true }
        if head.count >= 2, head[0] == 0x78, [0x01, 0x5e, 0x9c, 0xda].contains(head[1]) { return true }
        return false
    }

    // MARK: Matching

    /// Every `length`-byte piece of its sources, found by Rabin–Karp over a view; a hash hit is confirmed against the pieces.
    struct Matcher: Sendable {
        private static let base: UInt64 = 1_099_511_628_211
        let length: Int
        private let pieces: Set<[UInt8]>
        private let hashes: Set<UInt64>

        init(sources: [[UInt8]], length: Int) {
            self.length = length
            var pieces = Set<[UInt8]>()
            for source in sources where length > 0 && source.count >= length {
                for start in 0...(source.count - length) { pieces.insert(Array(source[start..<(start + length)])) }
            }
            self.pieces = pieces
            hashes = Set(pieces.map(Self.hash))
        }

        var isEmpty: Bool { pieces.isEmpty }

        private static func hash(_ window: some Collection<UInt8>) -> UInt64 {
            window.reduce(UInt64(0)) { $0 &* base &+ UInt64($1) }
        }

        func matches(_ view: [UInt8]) -> Bool {
            guard length > 0, view.count >= length else { return false }
            var power: UInt64 = 1
            for _ in 0..<(length - 1) { power = power &* Self.base }
            var h = Self.hash(view[0..<length])
            var start = 0
            while true {
                if hashes.contains(h), pieces.contains(Array(view[start..<(start + length)])) { return true }
                let next = start + length
                guard next < view.count else { return false }
                h = (h &- UInt64(view[start]) &* power) &* Self.base &+ UInt64(view[next])
                start += 1
            }
        }
    }

    // MARK: Lenient decoders

    private static func hexValue(_ b: UInt8) -> UInt8? {
        switch b {
        case 0x30...0x39: b - 0x30
        case 0x41...0x46: b - 0x41 + 10
        case 0x61...0x66: b - 0x61 + 10
        default: nil
        }
    }

    /// `%XX` decoded wherever it is well formed; everything else kept.
    static func percentDecoded(_ bytes: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var i = 0
        while i < bytes.count {
            if bytes[i] == 0x25, i + 2 < bytes.count, let hi = hexValue(bytes[i + 1]), let lo = hexValue(bytes[i + 2]) {
                out.append(hi << 4 | lo)
                i += 3
            } else {
                out.append(bytes[i])
                i += 1
            }
        }
        return out
    }

    /// JSON string escapes undone wherever they are well formed (`\uXXXX` below 0x80 to its byte; others kept); everything
    /// else kept.
    static func jsonUnescaped(_ bytes: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var i = 0
        while i < bytes.count {
            guard bytes[i] == 0x5c, i + 1 < bytes.count else { out.append(bytes[i]); i += 1; continue }
            let c = bytes[i + 1]
            switch c {
            case 0x22, 0x5c, 0x2f: out.append(c); i += 2
            case 0x6e: out.append(0x0a); i += 2
            case 0x72: out.append(0x0d); i += 2
            case 0x74: out.append(0x09); i += 2
            case 0x75 where i + 5 < bytes.count:
                let digits = bytes[(i + 2)...(i + 5)].compactMap(hexValue)
                if digits.count == 4, digits[0] == 0, digits[1] == 0, digits[2] < 8 {
                    out.append(digits[2] << 4 | digits[3])
                    i += 6
                } else {
                    out.append(bytes[i]); i += 1
                }
            default: out.append(bytes[i]); i += 1
            }
        }
        return out
    }
}

/// Ruling 90: the check a `GatewayReply` makes on what it writes while the gateway holds a provider key. Each SSE chunk is
/// checked whole (raw and decoded), and its events' content text is checked joined to the content text before it (a tail of
/// `tailBytes`), so a key the provider splits across events is caught. Content text is every string of each event's `data`
/// JSON except `type` values, in order; `data` that is not JSON counts whole.
struct KeyStreamGuard: Sendable {
    let redactor: KeyRedactor
    private var tail: [UInt8] = []
    private var started = false
    /// Enough to hold a piece in its longest form (16 bytes, each percent-encoded and then `\u`-escaped: 16 × 3 × 6).
    static let tailBytes = 288

    init(_ redactor: KeyRedactor) { self.redactor = redactor }

    /// Nil when `chunk` may be written; else why it is withheld.
    mutating func check(event chunk: Data) -> String? {
        let bytes = Array(chunk)
        if !started {
            started = true
            if KeyRedactor.isCompressed(bytes) { return "it was compressed and could not be checked" }
        }
        if redactor.leaks(bytes) { return "it held the provider key" }
        let joined = tail + Self.content(ofEvents: chunk)
        if redactor.leaks(joined) { return "it held the provider key" }
        tail = Array(joined.suffix(Self.tailBytes))
        return nil
    }

    /// Nil when a whole JSON body may be written; else why it is withheld.
    func check(body: Data) -> String? {
        if KeyRedactor.isCompressed(body) { return "it was compressed and could not be checked" }
        return redactor.leaks(Array(body)) ? "it held the provider key" : nil
    }

    static func content(ofEvents chunk: Data) -> [UInt8] {
        var out: [UInt8] = []
        let text = String(decoding: chunk, as: UTF8.self)
        for line in text.split(omittingEmptySubsequences: true, whereSeparator: { $0 == "\n" || $0 == "\r\n" || $0 == "\r" })
        where line.hasPrefix("data:") {
            let data = String(line.dropFirst(5).drop { $0 == " " })
            do {
                strings(of: try StrictJSON.parse(Data(data.utf8)), into: &out)
            } catch {
                out += Array(data.utf8)
            }
        }
        return out
    }

    private static func strings(of json: StrictJSON, into out: inout [UInt8]) {
        switch json {
        case .string(let s): out += Array(s.utf8)
        case .array(let items): for item in items { strings(of: item, into: &out) }
        case .object(let members): for m in members where m.key != "type" { strings(of: m.value, into: &out) }
        case .null, .bool, .number: break
        }
    }
}
