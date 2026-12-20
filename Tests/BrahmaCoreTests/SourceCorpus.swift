import Foundation

/// The package's Swift sources, read once per test process and shared by every source-scanning lint in this target
/// (`SafetyLint`, `EngineGitGuardTests` and the lints that use their `sources`/`code`). Each lint used to walk and read its
/// roots again, blank comments again for every rule, and run its patterns over native Swift strings that `NSRegularExpression`
/// can only reach through UTF-16 index translation; on a loaded machine those scans ran for hours. Here a file is read once
/// (`files`), its comment-blanked forms are made once (`File.code`, `File.slashCode`), and each is held as a UTF-16 backed
/// `ScanText` that the regular expressions read directly. The sources do not change while the tests run; `corpusMatchesDisk`
/// checks the cache against a fresh walk.
enum SourceCorpus {
    /// One source file: its repo-relative path and text, and the two comment-blanked forms the lints scan, made on first use.
    final class File: @unchecked Sendable {
        let path: String
        let text: String
        private let lock = NSLock()
        private var _code: ScanText?
        private var _slashCode: ScanText?

        init(path: String, text: String) { self.path = path; self.text = text }

        /// `EngineGitGuardTests.code(text)`: `//` comments blanked from the first `//` of each line.
        var code: ScanText { derived(\._code) { ScanText(EngineGitGuardTests.code(text)) } }
        /// `SafetyLint.slashLiteralCode(text)`: `//` comments blanked outside string literals.
        var slashCode: ScanText { derived(\._slashCode) { ScanText(SafetyLint.slashLiteralCode(text)) } }

        private func derived(_ slot: ReferenceWritableKeyPath<File, ScanText?>, _ make: () -> ScanText) -> ScanText {
            lock.lock(); defer { lock.unlock() }
            if let made = self[keyPath: slot] { return made }
            let made = make()
            self[keyPath: slot] = made
            return made
        }
    }

    private static let byDir = LintMemo<String, [File]>()
    private static let byPath = LintMemo<String, File>()

    /// The Swift sources under `dir` (repo-relative), sorted by path; each file is read once per process, whichever directory
    /// it is listed under.
    static func files(under dir: String, root: URL) throws -> [File] {
        let rootPath = root.standardizedFileURL.path
        return try byDir.value(rootPath + "\u{0}" + dir) {
            try walk(under: dir, root: root).map { path, url in
                try byPath.value(rootPath + "\u{0}" + path) { File(path: path, text: try String(contentsOf: url, encoding: .utf8)) }
            }
        }
    }

    /// The same list as `files`, read from disk now (no cache): what the cache must equal.
    static func uncached(under dir: String, root: URL) throws -> [(path: String, text: String)] {
        try walk(under: dir, root: root).map { ($0.path, try String(contentsOf: $0.url, encoding: .utf8)) }
    }

    /// The `.swift` files under `dir`, by repo-relative path, sorted (the walk the lints always did). Plan R: a scope may name
    /// one file (a file `MovedPaths.expanded` moved out of a scanned directory), and a path that does not exist throws.
    private static func walk(under dir: String, root: URL) throws -> [(path: String, url: URL)] {
        let base = root.appending(path: dir)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: base.path, isDirectory: &isDirectory) else { throw MissingSourcePath(path: dir) }
        if !isDirectory.boolValue {
            return base.pathExtension == "swift" ? [(dir.hasSuffix("/") ? String(dir.dropLast()) : dir, base)] : []
        }
        let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)
        let rootCount = root.standardizedFileURL.path.count
        var out: [(path: String, url: URL)] = []
        while let url = walker?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            out.append((String(url.standardizedFileURL.path.dropFirst(rootCount + 1)), url))
        }
        return out.sorted { $0.path < $1.path }
    }

    /// `text` with each line's `//` comment blanked by a rule, fast for the common line. Lines split as
    /// `String.split(separator: "\n")` splits them (a `"\r\n"` is one Character and does not split). A line with no `//`
    /// bytes is left as it is (no rule blanks it: two `/` Characters are two `/` bytes). A plain ASCII line with no `"\r"` has
    /// one byte per Character: `cut` gets its bytes and the offset of its first `//` and returns where the blank run starts
    /// (nil: keep it), and the bytes are blanked in place. Any other line with `//` goes to `slow`, the rule's Character-level
    /// form. Same output as mapping every line through `slow`; the searches are `memchr`/`memmem`, since a per-byte Swift loop
    /// in the debug-built tests took over a minute over the sources.
    static func blankLines(_ text: String, cut: (UnsafeBufferPointer<UInt8>, Int) -> Int?, slow: (Substring) -> String) -> String {
        var text = text
        return text.withUTF8 { bytes -> String in
            guard let base = bytes.baseAddress, bytes.count > 0 else { return String(decoding: bytes, as: UTF8.self) }
            var out = [UInt8](bytes)
            var replaced: [(range: Range<Int>, text: String)] = []
            let n = bytes.count
            var start = 0
            while start <= n {
                var end = n, search = start
                while search < n, let hit = memchr(base + search, 0x0A, n - search) {
                    let at = base.distance(to: hit.assumingMemoryBound(to: UInt8.self))
                    if at > 0 && bytes[at - 1] == 0x0D { search = at + 1; continue }
                    end = at
                    break
                }
                let length = end - start
                if length >= 2, let hit = memmem(base + start, length, "//", 2) {
                    let first = base.distance(to: hit.assumingMemoryBound(to: UInt8.self)) - start
                    let line = UnsafeBufferPointer(start: base + start, count: length)
                    if isPlainASCII(line) {
                        if let at = cut(line, first) {
                            out.withUnsafeMutableBufferPointer { _ = memset($0.baseAddress! + start + at, 0x20, length - at) }
                        }
                    } else {
                        replaced.append((start..<end, slow(Substring(String(decoding: line, as: UTF8.self)))))
                    }
                }
                start = end + 1
            }
            if replaced.isEmpty { return String(decoding: out, as: UTF8.self) }
            var result = "", at = 0
            for (range, text) in replaced {
                result += String(decoding: out[at..<range.lowerBound], as: UTF8.self) + text
                at = range.upperBound
            }
            return result + String(decoding: out[at...], as: UTF8.self)
        }
    }

    /// Every byte below 0x80 and none a `"\r"` (one byte per Character), checked 8 bytes at a time.
    static func isPlainASCII(_ line: UnsafeBufferPointer<UInt8>) -> Bool {
        guard let base = line.baseAddress else { return true }
        if memchr(base, 0x0D, line.count) != nil { return false }
        let raw = UnsafeRawPointer(base)
        var i = 0
        while i + 8 <= line.count {
            if raw.loadUnaligned(fromByteOffset: i, as: UInt64.self) & 0x8080_8080_8080_8080 != 0 { return false }
            i += 8
        }
        while i < line.count {
            if line[i] >= 0x80 { return false }
            i += 1
        }
        return true
    }
}

/// Code to scan, held as a UTF-16 backed `NSString` (what `NSRegularExpression` and the offset helpers read without
/// translating offsets into a native string's UTF-8), with the offsets of its line breaks for `line(of:)`.
struct ScanText: @unchecked Sendable {
    let ns: NSString
    /// `ns` bridged back: passing it to `NSRegularExpression` hands over `ns` itself.
    let string: String
    /// The code's UTF-16 units (what `argumentList` and the brace matchers walk).
    let units: [UInt16]
    private let newlines: [Int]

    init(_ code: String) {
        let units = Array(code.utf16)
        let ns = units.isEmpty ? NSString() : units.withUnsafeBufferPointer { NSString(characters: $0.baseAddress!, length: $0.count) }
        self.units = units
        self.ns = ns
        string = ns as String
        newlines = units.withUnsafeBufferPointer { buffer in
            var found: [Int] = []
            var i = 0
            while i < buffer.count {
                if buffer[i] == 10 { found.append(i) }
                i += 1
            }
            return found
        }
    }

    var length: Int { ns.length }

    /// The 1-based line of the UTF-16 offset (`SafetyLint.line(of:in:)`: one more than the line feeds before it).
    func line(of offset: Int) -> Int {
        var lo = 0, hi = newlines.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if newlines[mid] < offset { lo = mid + 1 } else { hi = mid }
        }
        return lo + 1
    }

    /// The line holding the UTF-16 offset: from just after the line feed before it to the next line feed (or the end).
    func lineBounds(of offset: Int) -> Range<Int> {
        let index = line(of: offset) - 1
        return (index == 0 ? 0 : newlines[index - 1] + 1)..<(index < newlines.count ? newlines[index] : ns.length)
    }

    func lineText(at offset: Int) -> String { SafetyLint.lineText(at: offset, in: ns) }

    /// Every match of `pattern` (compiled once per process).
    func matches(_ pattern: String, options: NSRegularExpression.Options = []) -> [NSTextCheckingResult] {
        LintRegex.get(pattern, options).matches(in: string, range: NSRange(location: 0, length: ns.length))
    }
}

/// Regular expressions compiled once per process, by pattern and options (`NSRegularExpression` is immutable and safe to
/// share between threads).
enum LintRegex {
    private static let cache = LintMemo<String, NSRegularExpression>()

    static func get(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
        cache.value("\(options.rawValue)\u{0}\(pattern)") { try! NSRegularExpression(pattern: pattern, options: options) }
    }

    /// `text.range(of: pattern, options: .regularExpression) != nil`, with the compiled pattern.
    static func found(_ pattern: String, in text: String) -> Bool {
        get(pattern).firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }
}

/// A value made once per key per process, behind a lock (the lints run in parallel tests). `make` runs under the lock, so a
/// second caller waits for the first instead of repeating the work; `make` must not ask the same memo again.
final class LintMemo<Key: Hashable, Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Key: Value] = [:]

    func value(_ key: Key, _ make: () throws -> Value) rethrows -> Value {
        lock.lock(); defer { lock.unlock() }
        if let made = values[key] { return made }
        let made = try make()
        values[key] = made
        return made
    }
}
