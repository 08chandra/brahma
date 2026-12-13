/// The one way the engine splits a path: on the UTF-8 byte `/` (0x2F), never on Swift `Character`.
///
/// A `/` followed by a combining mark (`/\u{301}`) is a single Character, so `"../\u{301}y".split(separator: "/")` is one
/// part: a `.`/`..` check passes it, and `openat`, `lstat` or `realpath` then resolve it through `..` (or through a link in
/// `link/\u{301}y`). The kernel splits on the byte, so the engine does too. 0x2F never occurs inside a multi-byte UTF-8
/// sequence, so every part of a `String` is itself valid UTF-8 and the `String` forms below lose nothing.
///
/// Shared by every path split in `BrahmaSafety` and `BrahmaCore` (`SafetyLint`'s `pathSplit` rule keeps it that way).
public enum PathBytes {
    public static let slash = UInt8(ascii: "/")

    /// The parts of `bytes` split on `/`, as `Array.split` would (`maxSplits`, `omittingEmpty` as its arguments).
    public static func byteComponents(bytes: some Collection<UInt8>, maxSplits: Int = .max, omittingEmpty: Bool = true) -> [[UInt8]] {
        Array(bytes).split(separator: slash, maxSplits: maxSplits, omittingEmptySubsequences: omittingEmpty).map(Array.init)
    }

    /// The parts of `path` split on the UTF-8 byte `/`, as bytes.
    public static func byteComponents(_ path: some StringProtocol, maxSplits: Int = .max, omittingEmpty: Bool = true) -> [[UInt8]] {
        byteComponents(bytes: path.utf8, maxSplits: maxSplits, omittingEmpty: omittingEmpty)
    }

    /// The parts of `path` split on the UTF-8 byte `/`: the byte-safe `path.split(separator: "/")` (same defaults).
    public static func components(_ path: some StringProtocol, maxSplits: Int = .max, omittingEmpty: Bool = true) -> [String] {
        byteComponents(path, maxSplits: maxSplits, omittingEmpty: omittingEmpty).map { String(decoding: $0, as: UTF8.self) }
    }

    /// The parts of `text` split on any of the ASCII bytes `separators` (`/` and `\` for an archive entry name; `/`, `-`,
    /// `_` and space for a search tokenizer). A non-ASCII separator would cut inside a multi-byte sequence, so it is refused.
    public static func components(_ text: some StringProtocol, separators: Set<UInt8>, omittingEmpty: Bool = true) -> [String] {
        precondition(separators.allSatisfy { $0 < 0x80 }, "PathBytes separators are ASCII bytes")
        return Array(text.utf8).split(omittingEmptySubsequences: omittingEmpty, whereSeparator: separators.contains)
            .map { String(decoding: $0, as: UTF8.self) }
    }

    /// The parts of `path` below `root`, compared as UTF-8 bytes (no case folding, no resolution): `[]` when `path` is
    /// `root`, nil unless `path` is `root` or lies under it. A root of `/` holds every absolute path.
    public static func components(of path: String, under root: String) -> [String]? {
        let p = Array(path.utf8), r = Array(root.utf8)
        if p == r { return [] }
        let base = r == [slash] ? r : r + [slash]
        guard p.count > base.count, p.starts(with: base) else { return nil }
        return byteComponents(bytes: p[base.count...]).map { String(decoding: $0, as: UTF8.self) }
    }

    /// `path` is `root` or lies under it, by UTF-8 bytes (no case folding: fold both first where the volume does).
    public static func isInside(_ path: String, _ root: String) -> Bool { components(of: path, under: root) != nil }

    /// `path` has a `.` or `..` part, split on the byte.
    public static func hasDotPart(_ path: some StringProtocol) -> Bool {
        byteComponents(path).contains { $0 == [0x2e] || $0 == [0x2e, 0x2e] }
    }

    /// One directory entry name: not empty, not `.` or `..`, without a `/` or NUL byte.
    public static func isValidName(_ name: [UInt8]) -> Bool {
        !name.isEmpty && name != [0x2e] && name != [0x2e, 0x2e] && !name.contains(slash) && !name.contains(0)
    }

    /// `isValidName(_:)` of the name's UTF-8 bytes.
    public static func isValidName(_ name: some StringProtocol) -> Bool { isValidName(Array(name.utf8)) }
}
