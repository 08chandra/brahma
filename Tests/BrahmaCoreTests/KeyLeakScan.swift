import Foundation
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan X1 Task 16 (test support): where a provider key could be left after a gateway turn. `scan` looks for `needle` (raw,
/// and in the forms a redactor knows: percent-encoded and JSON-escaped) in every regular file under each root (never
/// following a link), in every text column of every table of the store, and in each extra text (a recorded environment and
/// argv, the engine log). Returns one line per hit (`file <path>`, `db <table>.<column>`, `<extra name>`); empty: nowhere.
enum KeyLeakScan {
    static func forms(_ needle: String) -> [String] {
        var out = [needle]
        if let p = needle.addingPercentEncoding(withAllowedCharacters: .alphanumerics), p != needle { out.append(p) }
        if let data = try? JSONEncoder().encode(needle), let j = String(data: data, encoding: .utf8) {
            let inner = String(j.dropFirst().dropLast())
            if inner != needle { out.append(inner) }
        }
        out += base64Forms(needle)
        out += chunks(needle)
        return Array(Set(out)).sorted()
    }

    /// Ruling 84: the key base64-encoded wherever it starts in the encoded bytes (offsets 0, 1 and 2 of a 3-byte group): each
    /// form is the part of `base64(<offset bytes> + key)` that the key alone decides (the first group, when it holds an offset
    /// byte, and a last partial group are dropped).
    static func base64Forms(_ needle: String) -> [String] {
        let key = Data(needle.utf8)
        return (0..<3).compactMap { offset -> String? in
            let encoded = Array((Data(repeating: 0x41, count: offset) + key).base64EncodedString())
            let head = offset == 0 ? 0 : 4
            let tail = (offset + key.count) % 3 == 0 ? 0 : 4
            guard encoded.count - head - tail >= 16 else { return nil }
            return String(encoded[head..<(encoded.count - tail)])
        }
    }

    /// Ruling 84: every 16-character piece of the key (a truncated or wrapped copy is still a leak).
    static let chunkLength = 16
    static func chunks(_ needle: String) -> [String] {
        let c = Array(needle)
        guard c.count > chunkLength else { return [] }
        return (0...(c.count - chunkLength)).map { String(c[$0..<($0 + chunkLength)]) }
    }

    enum Decoded { case plain, decoded(Data), unscannable }
    /// Compressed sizes past this are not decoded (unscannable).
    static let maxCompressed = 16 << 20

    /// gzip (RFC 1952) and zlib (RFC 1950) bodies inflated; zstd is unscannable; anything else is plain. A zlib-looking file
    /// that does not inflate is plain (two bytes like `x^` also start text).
    static func decompressed(_ data: Data) -> Decoded {
        let b = Array(data.prefix(10))
        if b.count >= 4, b[0] == 0x28, b[1] == 0xb5, b[2] == 0x2f, b[3] == 0xfd { return .unscannable }
        if b.count >= 2, b[0] == 0x1f, b[1] == 0x8b {
            guard data.count <= maxCompressed, b.count == 10, b[2] == 8 else { return .unscannable }
            let bytes = Array(data)
            var i = 10
            let flags = b[3]
            if flags & 0x04 != 0 {
                guard i + 2 <= bytes.count else { return .unscannable }
                i += 2 + Int(bytes[i]) + Int(bytes[i + 1]) << 8
            }
            for bit in [UInt8(0x08), 0x10] where flags & bit != 0 {
                while i < bytes.count, bytes[i] != 0 { i += 1 }
                i += 1
            }
            if flags & 0x02 != 0 { i += 2 }
            guard i < bytes.count - 8 else { return .unscannable }
            guard let inner = try? (Data(bytes[i..<(bytes.count - 8)]) as NSData).decompressed(using: .zlib) as Data else { return .unscannable }
            return .decoded(inner)
        }
        if b.count >= 2, b[0] == 0x78, [0x01, 0x5e, 0x9c, 0xda].contains(b[1]), data.count <= maxCompressed, data.count > 6 {
            guard let inner = try? (Data(data.dropFirst(2).dropLast(4)) as NSData).decompressed(using: .zlib) as Data else { return .plain }
            return .decoded(inner)
        }
        return .plain
    }

    static func scan(home: URL, runDir: URL, db: Store, needle: String, roots: [URL] = [], extra: [String: String] = [:]) -> [String] {
        let forms = Self.forms(needle).map { Data($0.utf8) }
        var hits: [String] = []
        var seen = Set<String>()
        for root in [home, runDir] + roots {
            let rootPath = root.resolvingSymlinksInPath().path
            guard let e = FileManager.default.enumerator(at: URL(fileURLWithPath: rootPath), includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                                                         options: []) else { continue }
            for case let url as URL in e {
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values?.isSymbolicLink != true, values?.isRegularFile == true, seen.insert(url.path).inserted else { continue }
                guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else {
                    // A file another program removed while the scan ran is not a hit; one still there but unreadable is.
                    if FileManager.default.fileExists(atPath: url.path) { hits.append("unreadable \(url.path)") }
                    continue
                }
                if forms.contains(where: { data.range(of: $0) != nil }) { hits.append("file \(url.path)"); continue }
                // Ruling 90: a compressed file is decoded (bounded) and scanned; one that cannot be decoded is unscannable,
                // which counts as a hit (the scan never passes what it could not read).
                switch Self.decompressed(data) {
                case .plain: break
                case .decoded(let inner): if forms.contains(where: { inner.range(of: $0) != nil }) { hits.append("file \(url.path) (compressed)") }
                case .unscannable: hits.append("unscannable \(url.path)")
                }
            }
        }
        let texts = Self.forms(needle)
        do {
            try db.writer.read { db in
                let tables = try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
                for t in tables {
                    for c in try db.columns(in: t) {
                        for f in texts {
                            let n = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \"\(t)\" WHERE instr(CAST(\"\(c.name)\" AS TEXT), ?) > 0",
                                                     arguments: [f]) ?? 0
                            if n > 0 { hits.append("db \(t).\(c.name)") }
                        }
                    }
                }
            }
        } catch {
            hits.append("db unreadable: \(error)")
        }
        for (name, text) in extra.sorted(by: { $0.key < $1.key }) where texts.contains(where: text.contains) { hits.append(name) }
        return hits
    }
}

/// The engine log of a test's orchestrator (`Orchestrator.logSink`).
final class LogCapture: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func append(_ line: String) { lock.withLock { lines.append(line) } }
    var text: String { lock.withLock { lines.joined() } }
}
