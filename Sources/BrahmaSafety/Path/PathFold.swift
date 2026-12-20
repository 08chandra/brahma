import Foundation

/// The one way the engine compares file names as macOS's default volume does (APFS, case-insensitive): two names with the
/// same folded form name one file there. `lowercased()` is not that comparison: the volume also reads U+017F as `s`, U+212A
/// as `k`, U+00DF as `ss`, the ligatures U+FB00 to U+FB06 as their letters, U+037E as `;` and U+1FEF as a backtick, so a
/// deny-list or a dedupe over `lowercased()` names misses a spelling that opens the very file it lists.
///
/// A folded name is for comparing, never for opening, storing or showing: its length differs from the name's. It is only as
/// good as the volume's own table, which `PathFoldTests` measures with real files. A case-sensitive volume tells more names
/// apart; comparing folded there refuses or joins more than it must, which is the safe side for a deny-list.
public enum PathFold {
    /// `text` (a name or a whole path) folded: canonically decomposed (so marks stand in canonical order before any of them
    /// folds to a letter), case-folded without a locale, decomposed again. Decomposed twice before the folding: Foundation puts
    /// marks in order before it takes U+0F73, U+0F75 and U+0F81 apart, and the marks they hold are in order only after a second
    /// pass. Decomposed rather than composed, because Foundation composes some letters outside the basic plane wrongly (U+10438
    /// U+0308 becomes U+04E5) and two names would be one. No scalar folds to `/`, so a path keeps its components: `fold(path)` is
    /// its folded parts joined.
    public static func fold(_ text: String) -> String {
        // ASCII folds to its lower case: nearly every path, and the comparison is made on every sandbox check.
        if isASCII(text) { return text.lowercased() }
        var mapped = text
        if text.unicodeScalars.contains(where: isVolumeOnly) {
            mapped = text.unicodeScalars.reduce(into: "") { $0 += volumeOnly[$1] ?? String($1) }
        }
        let folded = mapped.decomposedStringWithCanonicalMapping.decomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive], locale: nil)
        var out = folded.decomposedStringWithCanonicalMapping
        out.makeContiguousUTF8()
        return out
    }

    /// `fold` of a name's bytes as git or an archive gives them (bytes that are not UTF-8 are repaired, as everywhere).
    public static func fold(bytes: some Collection<UInt8>) -> String { fold(String(decoding: bytes, as: UTF8.self)) }

    /// Whether `a` and `b` name one file on such a volume.
    public static func same(_ a: String, _ b: String) -> Bool { PathBytes.equal(fold(a), fold(b)) }

    /// Eight bytes at a time: this runs on every comparison of two paths, in unoptimized test builds too.
    private static func isASCII(_ text: String) -> Bool {
        var text = text
        return text.withUTF8 { bytes in
            let raw = UnsafeRawBufferPointer(bytes)
            var at = 0
            while at + 8 <= raw.count {
                if raw.loadUnaligned(fromByteOffset: at, as: UInt64.self) & 0x8080_8080_8080_8080 != 0 { return false }
                at += 8
            }
            while at < raw.count {
                if raw[at] & 0x80 != 0 { return false }
                at += 1
            }
            return true
        }
    }

    private static func isVolumeOnly(_ u: Unicode.Scalar) -> Bool {
        (0x1C80...0x1C88).contains(u.value) || u.value == 0x105C9 || u.value == 0x105E4
    }

    /// What the volume folds or takes apart and Foundation leaves alone: U+1C80 to U+1C88, historic letter variants of plain
    /// letters, and U+105C9 and U+105E4, letters that are another one with a dot above (Unicode 16).
    private static let volumeOnly: [Unicode.Scalar: String] = [
        "\u{1C80}": "\u{0432}", "\u{1C81}": "\u{0434}", "\u{1C82}": "\u{043E}", "\u{1C83}": "\u{0441}", "\u{1C84}": "\u{0442}",
        "\u{1C85}": "\u{0442}", "\u{1C86}": "\u{044A}", "\u{1C87}": "\u{0463}", "\u{1C88}": "\u{A64B}",
        "\u{105C9}": "\u{105D2}\u{0307}", "\u{105E4}": "\u{105DA}\u{0307}",
    ]
}
