import Testing
import Foundation

/// Plan P Task 1: the unit tier (every test without `.processTier`/`.liveTier`) gains no wall-clock wait and no real process.
/// `Fixtures/unit-tier-baseline.tsv` (`scripts/unit-tier-scan.sh --write`) lists what was there when the tiers began; each
/// count may only shrink, and a file not on it has none. A test that needs a real process, port or sleep moves to a
/// `@Suite(.scratch, .processTier)` of its own (a `<File>+Process.swift`), keeping a unit sibling on fakes.
@Suite(.scratch) struct UnitTierHygieneTests {
    static let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    static let baselineURL = tests.appending(path: "BrahmaCoreTests/Fixtures/unit-tier-baseline.tsv")

    /// The constructs and their patterns: the same as `scripts/unit-tier-scan.sh`.
    static let constructs: [(name: String, pattern: String)] = [
        ("task_sleep", #"Task\.sleep"#),
        ("thread_sleep", #"Thread\.sleep"#),
        ("usleep", #"usleep\("#),
        ("process", #"Process\(\)"#),
        ("shell_sleep", #"(^|[^A-Za-z_.])sleep [0-9]"#),
        ("port_bind", #"(^|[^A-Za-z_.])bind\("#),
        ("date_deadline", #"Date\(\)\.addingTimeInterval\(|Date\(\) *[<>]"#),
    ]

    /// `file → construct → count` for every unit-tier test file now.
    static func scan() throws -> [String: [String: Int]] {
        let regexes = try constructs.map { ($0.name, try NSRegularExpression(pattern: $0.pattern)) }
        let suiteDecl = try NSRegularExpression(pattern: #"^\s*(@[A-Za-z]+\s+)*@Suite\("#)
        var out: [String: [String: Int]] = [:]
        let e = try #require(FileManager.default.enumerator(at: tests, includingPropertiesForKeys: nil))
        for case let url as URL in e where url.pathExtension == "swift" && url.lastPathComponent != "UnitTierHygieneTests.swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            let lines = text.components(separatedBy: "\n")
            let suites = lines.filter { suiteDecl.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }
            let tiered = suites.filter { $0.contains(".processTier") || $0.contains(".liveTier") || $0.contains(#""BRAHMA_LIVE"] == "1""#) }
            if !suites.isEmpty && tiered.count == suites.count { continue }
            let file = String(url.path.dropFirst(tests.path.count + 1))
            for line in lines {
                for (name, re) in regexes {
                    let n = re.numberOfMatches(in: line, range: NSRange(line.startIndex..., in: line))
                    if n > 0 { out[file, default: [:]][name, default: 0] += n }
                }
            }
        }
        return out
    }

    static func baseline() throws -> [String: [String: Int]] {
        var out: [String: [String: Int]] = [:]
        for row in try String(contentsOf: baselineURL, encoding: .utf8).split(separator: "\n") {
            let cols = row.split(separator: "\t").map(String.init)
            guard cols.count == 3, let n = Int(cols[2]) else { continue }
            out[cols[0], default: [:]][cols[1]] = n
        }
        return out
    }

    @Test func baselineOnlyShrinks() throws {
        let now = try Self.scan(), base = try Self.baseline()
        #expect(!base.isEmpty)
        var grew: [String] = []
        for (file, counts) in now where base[file] != nil {
            for (construct, n) in counts where n > base[file]?[construct] ?? 0 {
                grew.append("\(file) \(construct): \(n) > \(base[file]?[construct] ?? 0)")
            }
        }
        #expect(grew.sorted() == [], "the unit tier gained waits or processes: use Signal/an injected clock/a fake, or move the test to .processTier")
    }

    @Test func noNewFileInBaseline() throws {
        let now = try Self.scan(), base = try Self.baseline()
        let fresh = now.filter { base[$0.key] == nil }.map { "\($0.key): \($0.value.sorted { $0.key < $1.key })" }.sorted()
        #expect(fresh == [], "a file not on the unit-tier baseline has no sleeps, processes, binds or Date() deadlines")
    }
}
