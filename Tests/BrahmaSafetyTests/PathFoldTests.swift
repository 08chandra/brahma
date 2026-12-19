import Testing
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import BrahmaSafety

/// `PathFold` is the volume's own comparison of names: what it says is one name is one file on disk, and what it keeps apart is
/// two. Measured here with real files, so a macOS whose volume or Foundation folds differently fails these tests.
@Suite(.scratch) struct PathFoldTests {
    /// The code points beyond A to Z that the volume reads as ASCII.
    static let asciiLookalikes: [(scalar: Unicode.Scalar, ascii: String)] = [
        ("\u{17F}", "s"), ("\u{212A}", "k"), ("\u{DF}", "ss"), ("\u{1E9E}", "ss"), ("\u{FB00}", "ff"), ("\u{FB01}", "fi"),
        ("\u{FB02}", "fl"), ("\u{FB03}", "ffi"), ("\u{FB04}", "ffl"), ("\u{FB05}", "st"), ("\u{FB06}", "st"), ("\u{37E}", ";"),
        ("\u{1FEF}", "`"),
    ]

    /// Whether the test volume is one the measurement is about: APFS, case-insensitive (macOS's default).
    static let volumeFolds: Bool = {
        #if canImport(Darwin)
        let path = FileManager.default.temporaryDirectory.path   // raw-temp-api: read-only, asks the volume how it compares names
        var fs = statfs()
        guard statfs(path, &fs) == 0 else { return false }
        let type = withUnsafeBytes(of: fs.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return type == "apfs" && pathconf(path, _PC_CASE_SENSITIVE) == 0
        #else
        return false
        #endif
    }()

    /// Every scalar the function changes (surrogates are no scalars; unassigned ones are changed by neither side).
    static let changed: [Unicode.Scalar] = (UInt32(0x80)...0x10FFFF).compactMap(Unicode.Scalar.init).filter {
        let s = String($0)
        return !PathBytes.equal(PathFold.fold(s), s)
    }

    /// Whether a file made under the name `a` opens under the name `b`; nil when `a` cannot be made. The file is removed.
    static func opens(_ dir: URL, _ a: String, as b: String) -> Bool? {
        let path = dir.path + "/" + a
        let made = open(path, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW, 0o600)
        guard made >= 0 else { return nil }
        close(made)
        defer { unlink(path) }
        let other = open(dir.path + "/" + b, O_RDONLY | O_NOFOLLOW)
        if other >= 0 { close(other) }
        return other >= 0
    }

    @Test func foldsWhatTheVolumeReadsAsASCII() {
        #expect(Self.asciiLookalikes.count == 13)
        for (scalar, ascii) in Self.asciiLookalikes {
            #expect(PathFold.fold("a\(scalar)b") == "a\(ascii)b", "U+\(String(scalar.value, radix: 16))")
        }
        // No other scalar folds into ASCII.
        let into = Self.changed.filter { PathFold.fold(String($0)).utf8.allSatisfy { $0 < 0x80 } }
        #expect(Set(into) == Set(Self.asciiLookalikes.map(\.scalar)))
        #expect(PathFold.fold("Src/PyTest.INI") == "src/pytest.ini")
        #expect(PathFold.same(".CLAUDE", ".claude") && !PathFold.same(".claude", ".claud"))
    }

    /// The pin: a file made under each changed scalar's name opens under the folded one.
    @Test(.enabled(if: volumeFolds, "the test volume is not a case-insensitive APFS volume, so names do not fold on it"))
    func everyChangedScalarIsOneFileOnDisk() throws {
        let dir = try tempDir()
        for (scalar, ascii) in Self.asciiLookalikes {
            #expect(Self.opens(dir, "n\(scalar)m", as: "n\(ascii)m") == true, "U+\(String(scalar.value, radix: 16))")
        }
        #expect(Self.changed.count > 2000)
        var apart: [String] = []
        for scalar in Self.changed {
            let s = "n" + String(scalar)
            if Self.opens(dir, s, as: PathFold.fold(s)) != true { apart.append("U+" + String(scalar.value, radix: 16)) }
        }
        #expect(apart.isEmpty, "folded together but two files on this volume: \(apart.prefix(20))")
    }

    /// The other side of the pin: a scalar's other cases and canonical forms are one file exactly when they fold alike.
    @Test(.enabled(if: volumeFolds, "the test volume is not a case-insensitive APFS volume, so names do not fold on it"))
    func otherFormsAgreeWithTheDisk() throws {
        let dir = try tempDir()
        var wrong: [String] = []
        func compare(_ a: String, _ b: String) {
            guard !PathBytes.equal(a, b), let disk = Self.opens(dir, "n" + a, as: "n" + b) else { return }
            if disk != PathFold.same("n" + a, "n" + b) {
                wrong.append("\(a.unicodeScalars.map { String($0.value, radix: 16) }) \(b.unicodeScalars.map { String($0.value, radix: 16) }) disk \(disk)")
            }
        }
        for v in UInt32(0x80)...0x1FFFF {
            guard let u = Unicode.Scalar(v), u.properties.generalCategory != .unassigned, u.properties.generalCategory != .privateUse else { continue }
            let s = String(u)
            for other in Set([s.lowercased(), s.uppercased(), s.decomposedStringWithCanonicalMapping, s.precomposedStringWithCompatibilityMapping])
                where !other.utf8.contains(PathBytes.slash) { compare(s, other) }
        }
        // Marks in another order, a mark that folds to a letter, and a letter outside the basic plane that Foundation composes
        // wrongly.
        compare("\u{3B1}\u{345}\u{301}", "\u{1FB4}"); compare("\u{3B1}\u{345}\u{301}", "\u{3AC}\u{3B9}")
        compare("\u{10410}\u{308}", "\u{4E5}"); compare("\u{10410}\u{308}", "\u{10438}\u{308}")
        compare("s\u{301}", "\u{17F}\u{301}"); compare("\u{15B}", "\u{17F}\u{301}")
        #expect(wrong.isEmpty, "\(wrong.prefix(20))")
    }

    /// Names people use: each stays itself, and names the volume keeps apart stay apart.
    @Test func ordinaryNamesStayApart() {
        #expect(PathFold.same("Straße.md", "STRASSE.MD") && PathFold.same("Straße.md", "strasse.md"))
        #expect(!PathFold.same("Straße.md", "Strase.md"))
        #expect(!PathFold.same("\u{130}", "i") && !PathFold.same("\u{131}", "i") && !PathFold.same("\u{130}", "\u{131}"))
        #expect(PathFold.same("\u{130}", "i\u{307}"))
        #expect(PathFold.same("ΟΔΟΣ", "οδος") && !PathFold.same("οδός", "οδος"))
        #expect(PathFold.same("caf\u{E9}", "cafe\u{301}") && !PathFold.same("café", "cafe"))
        for (a, b) in [("資料", "资料"), ("👩‍💻", "👩"), ("❤️", "❤"), ("ａ", "a"), ("①", "1"), ("²", "2"), ("…", "..."), ("р", "p")] {
            #expect(!PathFold.same(a, b), "\(a) \(b)")
        }
        for name in ["資料.txt", "👩‍💻.md", "ı.txt", "\u{301}y"] { #expect(PathBytes.equal(PathFold.fold(name), name.decomposedStringWithCanonicalMapping)) }
    }

    /// A path keeps its parts, and no scalar folds to a `/` or a NUL.
    @Test func aPathKeepsItsParts() {
        for scalar in Self.changed {
            #expect(!PathFold.fold(String(scalar)).utf8.contains { $0 == PathBytes.slash || $0 == 0 })
        }
        for path in ["/a/\u{301}b/Straße", "\u{1FB4}/\u{345}/\u{FB03}x", "/\u{338}/K\u{212A}"] {
            #expect(PathBytes.components(PathFold.fold(path)) == PathBytes.components(path).map(PathFold.fold))
            #expect(PathBytes.equal(PathFold.fold(PathFold.fold(path)), PathFold.fold(path)))
        }
        #expect(PathFold.fold(bytes: [0x2E, 0xC5, 0xBF]) == ".s")
        #expect(PathFold.fold(bytes: [0xFF, 0x41]) == "\u{FFFD}a")
    }

    #if canImport(Darwin)
    /// `SandboxPath` compares with it, whatever the lengths of the two spellings, and hands back the path's own spelling.
    @Test func sandboxPathsCompareFolded() {
        #expect(SandboxPath.isInside("/w/Straße/x", "/w/STRASSE") && SandboxPath.isInside("/w/strasse/x", "/w/Straße"))
        #expect(SandboxPath.overlaps("/w/\u{17F}ecrets", "/w/secrets/a") && !SandboxPath.overlaps("/w/secrets2", "/w/\u{17F}ecrets"))
        #expect(SandboxPath.components(of: "/w/STRASSE/Ärger/\u{301}x", under: "/w/straße") == ["Ärger", "\u{301}x"])
        #expect(SandboxPath.components(of: "/w/\u{212A}/a", under: "/W/k/") == ["a"])
        #expect(SandboxPath.components(of: "/w/a", under: "/w/a") == [])
        #expect(SandboxPath.components(of: "/w/ab", under: "/w/a") == nil)
        #expect(SandboxPath.components(of: "/w", under: "/w/a") == nil)
        #expect(SandboxPath.components(of: "w/a", under: "/w") == nil)
    }

    /// A grant of a directory holds only in the volume's own spelling: one that opens it under another name is refused.
    @Test func aPinnedDirectoryIsSpelledAsOnDisk() throws {
        let top = URL(fileURLWithPath: SandboxPath.resolve(try tempDir().path), isDirectory: true)
        for (made, others) in [("strasse", ["straße", "\u{17F}trasse", "STRASSE"]), ("cafe\u{301}", ["CAFE\u{301}"]), ("Köln", ["köln"])] {
            try FileManager.default.createDirectory(at: top.appending(path: made), withIntermediateDirectories: false)
            let resolved = SandboxPath.resolve(top.path + "/" + made)
            #expect(SandboxPath.isPinnedDirectory(resolved), "\(made)")
            for other in others { #expect(!SandboxPath.isPinnedDirectory(top.path + "/" + other), "\(other)") }
        }
    }

    /// A place under a root whose folded form has another length is still walked by its own parts.
    @Test func aPlaceUnderAFoldedRoot() throws {
        let top = URL(fileURLWithPath: SandboxPath.resolve(try tempDir().path), isDirectory: true)
        let ws = top.appending(path: "Gro\u{DF}e Stra\u{1E9E}e \u{FB03}", directoryHint: .isDirectory)
        let sub = ws.appending(path: "Ma\u{DF}e/\u{301}d", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let place = try Place.verify(sub, kind: .directory, under: ws)
        #expect(PathBytes.equal(place.resolvedPath, PathBytes.trimmingTrailingSlashes(sub.path)))
    }
    #endif

    @Test func theKernelsOwnNamesAreFolded() {
        #expect(ArtifactKind.ext(of: "a/run.wor\u{212A}flow") == "workflow" && ArtifactKind.ext(of: "x.\u{17F}cpt") == "scpt")
        #expect(ArtifactKind.ext(of: "a.PNG") == "png" && ArtifactKind.ext(of: "Straße") == "" && ArtifactKind.ext(of: ".env") == "env")
        #expect(ArchiveRatio.nameKey(Array("A/te\u{FB06}s".utf8)) == ArchiveRatio.nameKey(Array("a\\./TESTS".utf8)))
        #expect(WorktreeCommitOp.foldedName(Array(".Brahma-Tmp".utf8)) == ".brahma-tmp")
    }
}
