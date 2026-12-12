import Foundation
import GRDB
@testable import BrahmaCore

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
                guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { hits.append("unreadable \(url.path)"); continue }
                if forms.contains(where: { data.range(of: $0) != nil }) { hits.append("file \(url.path)") }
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
