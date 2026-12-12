import Testing
import Foundation
import BrahmaCore
@testable import BrahmaAppModel

@MainActor @Suite(.scratch) struct DiffModelTests {
    /// A unified patch of `files` files; file `i` adds `adds[i]` lines and removes `dels[i]`, in one hunk each, plus 2 context lines.
    static func patch(adds: [Int], dels: [Int], rename: Bool = false) -> String {
        var out = ""
        for (i, (a, d)) in zip(adds, dels).enumerated() {
            let path = "src/file\(i).swift"
            if rename, i == 0 {
                out += "diff --git a/src/old0.swift b/\(path)\nsimilarity index 90%\nrename from src/old0.swift\nrename to \(path)\n"
                out += "--- a/src/old0.swift\n+++ b/\(path)\n"
            } else {
                out += "diff --git a/\(path) b/\(path)\nindex 1111111..2222222 100644\n--- a/\(path)\n+++ b/\(path)\n"
            }
            out += "@@ -10,\(d + 2) +10,\(a + 2) @@ func hunk\(i)()\n"
            out += " context one\n"
            for n in 0..<d { out += "-removed \(n)\n" }
            for n in 0..<a { out += "+added \(n)\n" }
            out += " context two\n"
        }
        return out
    }

    @Test func diffStatParse() throws {
        let text = Self.patch(adds: [20, 20, 20, 20, 20, 20], dels: [9, 5, 5, 5, 5, 5], rename: true)
        let m = DiffModel.parse(patch: text)
        #expect(m.files.count == 6 && m.added == 120 && m.removed == 34)
        #expect(m.statLine == "+120 −34 · 6 files")
        #expect(!m.truncated && !m.hasHidden)
        try #require(m.files.count > 1)
        let first = m.files[0]
        #expect(first.path == "src/file0.swift" && first.oldPath == "src/old0.swift" && first.added == 20 && first.removed == 9)
        #expect(m.files[1].oldPath == nil)
        try #require(first.hunks.count == 1)
        let hunk = first.hunks[0]
        #expect(hunk.header == "@@ -10,11 +10,22 @@ func hunk0()")
        #expect(hunk.lines.first == DiffLine(kind: .ctx, text: "context one", oldNo: 10, newNo: 10))
        try #require(hunk.lines.count > 1)
        #expect(hunk.lines[1] == DiffLine(kind: .del, text: "removed 0", oldNo: 11, newNo: nil))
        let firstAdd = hunk.lines.first { $0.kind == .add }
        #expect(firstAdd == DiffLine(kind: .add, text: "added 0", oldNo: nil, newNo: 11))
        #expect(hunk.lines.last == DiffLine(kind: .ctx, text: "context two", oldNo: 20, newNo: 31))
        #expect(DiffModel.parse(patch: Self.patch(adds: [1], dels: [0])).statLine == "+1 −0 · 1 file")
        #expect(DiffModel.parse(patch: "").statLine == "+0 −0 · 0 files")
        // `\ No newline at end of file` and unknown lines never count.
        let odd = DiffModel.parse(patch: Self.patch(adds: [1], dels: [1]) + "\\ No newline at end of file\n")
        #expect(odd.added == 1 && odd.removed == 1)
    }

    @Test func diffCappedAt5000() {
        let big = Self.patch(adds: [6_000], dels: [0])
        let m = DiffModel.parse(patch: big)
        #expect(m.truncated)
        let lines = m.files.flatMap { $0.hunks.flatMap(\.lines) }.count
        #expect(lines <= 5_000 && lines >= 4_990)
        #expect(m.added <= 5_000)
        let small = DiffModel.parse(patch: big, maxLines: 100)
        #expect(small.truncated && small.files.flatMap { $0.hunks.flatMap(\.lines) }.count <= 100)
        // A patch within the cap is whole.
        #expect(!DiffModel.parse(patch: Self.patch(adds: [4_000], dels: [0])).truncated)
    }

    // MARK: Final wave B3 — item 16 (parser-differential class) and item 27 (C6 M1)

    /// Item 16: a deleted file whose path holds ` b/` takes its path from `--- a/` in the engine; the app reads the same (one header
    /// reading, `ChangesPatch.applyHeaderLine`), so the diff verifies instead of being refused whole.
    @Test func deletedFileWithBSlashInPathAgrees() throws {
        let path = "docs/a b/notes.md"
        let patch = "diff --git a/\(path) b/\(path)\ndeleted file mode 100644\nindex 1111111..0000000\n--- a/\(path)\t\n+++ /dev/null\n@@ -1,2 +0,0 @@\n-one\n-two\n"
        let m = DiffModel.parse(patch: patch)
        let engine = ChangesPatch.identity(patch)
        #expect(engine.paths == [path] && m.files.map(\.path) == [path], "\(m.files.map(\.path))")
        #expect(ChangesTabModel.verify(m, paths: engine.paths, hunks: engine.hunks) == nil)
        try #require(m.files.count > 0)
        #expect(m.files[0].removed == 2 && m.files[0].hunks[0].lines.map(\.oldNo) == [1, 2])
        // A rename still carries its old path (the app's own field; not part of the identity).
        let renamed = DiffModel.parse(patch: Self.patch(adds: [1], dels: [1], rename: true))
        #expect(renamed.files[0].oldPath == "src/old0.swift" && renamed.files[0].path == "src/file0.swift")
        // A pure rename (100 % similar: no `---`/`+++` lines) is named by `rename to` on BOTH sides, never by the `diff --git` halves.
        let pure = "diff --git a/old name.txt b/plain.txt\nsimilarity index 100%\nrename from old name.txt\nrename to plain.txt\n"
        let p = DiffModel.parse(patch: pure)
        #expect(p.files.map(\.path) == ["plain.txt"] && p.files[0].oldPath == "old name.txt" && ChangesPatch.identity(pure).paths == ["plain.txt"])
        #expect(ChangesTabModel.verify(p, paths: ChangesPatch.identity(pure).paths, hunks: ChangesPatch.identity(pure).hunks) == nil)
    }

    /// Item 16: a CRLF patch — `@@ … @@\r` headers and `\r`-ended lines. The app splits with the engine's splitter and shows the
    /// engine's line text (one trailing CR read as the line ending), so both read the same header and the same lines; the header is
    /// read (not (0, 0)), and the shown rows mark the CR ending (M-4).
    @Test func crlfPatchAgreesWithTheEngine() throws {
        let patch = "diff --git a/w.txt b/w.txt\r\n--- a/w.txt\r\n+++ b/w.txt\r\n@@ -1,2 +1,2 @@\r\n one\r\n-two\r\n+TWO\r\n"
        let m = DiffModel.parse(patch: patch)
        let engine = ChangesPatch.identity(patch)
        #expect(m.files.map(\.path) == engine.paths && m.files.count == 1, "\(m.files.map(\.path)) vs \(engine.paths)")
        #expect(ChangesTabModel.verify(m, paths: engine.paths, hunks: engine.hunks) == nil)
        #expect(engine.hunks == [[HunkSpan(oldStart: 1, newStart: 1, old: 2, new: 2, shown: 3)]], "the header is read despite its CR: \(engine.hunks)")
        try #require(m.files.count > 0)
        let lines = m.files[0].hunks[0].lines
        #expect(lines.map(\.text) == ["one", "two", "TWO"] && lines.allSatisfy(\.endsWithCR), "\(lines)")
        #expect(lines.map(\.oldNo) == [1, 2, nil] && lines.map(\.newNo) == [1, nil, 2])
        #expect(DiffAnchoring.starts("@@ -1,2 +1,2 @@\r") == (1, 1) && DiffAnchoring.headerRange("@@ -1,2 +1,2 @@\r") == "@@ -1,2 +1,2 @@")
        #expect(DiffAnchoring.starts("@@ -1,2 +1,2 @@\r\r") == (0, 0), "only one CR is a line ending")
        #expect(m.highlighted(file: 0).allSatisfy { $0.last?.text == "⟦U+000D⟧" && $0.last?.hidden == true }, "\(m.highlighted(file: 0))")
        // An LF line never carries the marker; the CR flag is false.
        let lf = DiffModel.parse(patch: Self.patch(adds: [1], dels: [0]))
        #expect(lf.files[0].hunks[0].lines.allSatisfy { !$0.endsWithCR } && !lf.highlighted(file: 0).contains { $0.last?.text == "⟦U+000D⟧" })
    }

    /// Item 16: the app's line text IS the engine's (`ChangesPatch.lineText`): the first scalar dropped, one trailing CR removed,
    /// nothing else — a combining mark after the marker, a lone `\r` line, an empty line, all read alike.
    @Test func lineTextIsTheEnginesRule() {
        for raw in ["+a", "+a\r", "+a\r\r", "+\u{301}x", "-", " ", "+\r", "\\ No newline at end of file", ""] {
            #expect(ChangesPatch.lineText(raw) == DiffAnchoring.shownText(raw), "\(raw.debugDescription)")
        }
        #expect(ChangesPatch.lineText("+a\r\r") == "a\r" && ChangesPatch.lineText("+\r") == "" && ChangesPatch.lineText("") == "")
    }

    /// Item 27 (C6 M1): the largest readable hunk start (nine digits) numbers its lines without trapping; an unreadable header
    /// (too many digits) reads (0, 0) in both readers, never a trap; and the parse keeps at most `maxFiles` files, marked cut.
    @Test func hugeHunkHeadersNeverTrapAndFilesAreCapped() {
        let big = "diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -999999999,2 +999999999,2 @@\n a\n-b\n+c\n"
            + "@@ -99999999999999999999,1 +9223372036854775807,1 @@\n d\n"
        let m = DiffModel.parse(patch: big)
        let engine = ChangesPatch.identity(big)
        #expect(m.files[0].hunks.count == 2 && m.files[0].hunks[0].oldStart == 999_999_999 && m.files[0].hunks[0].lines[1].oldNo == 1_000_000_000)
        #expect(m.files[0].hunks[1].oldStart == 0 && m.files[0].hunks[1].newStart == 0 && m.files[0].hunks[1].lines.first?.oldNo == 0)
        #expect(ChangesTabModel.verify(m, paths: engine.paths, hunks: engine.hunks) == nil)
        var many = ""
        for i in 0..<(DiffModel.maxFiles + 5) { many += "diff --git a/f\(i) b/f\(i)\n--- a/f\(i)\n+++ b/f\(i)\n@@ -1 +1 @@\n-a\n+b\n" }
        let capped = DiffModel.parse(patch: many)
        #expect(capped.files.count == DiffModel.maxFiles && capped.truncated && capped.added == DiffModel.maxFiles)
        // The cut parse is a prefix of the engine's reading, so it still verifies (Ruling C7a-2) and shows marked cut.
        #expect(RefBodies.verifiedDiff(patch: many, gate: GlobalSearch.TextGate(knownValues: []))?.truncated == true)
        #expect(DiffModel.maxFiles == ChangesLimits.maxFiles)
    }

    @Test func diffHiddenCharactersFlagged() {
        var text = Self.patch(adds: [2], dels: [0])
        text = text.replacingOccurrences(of: "+added 1\n", with: "+added \u{202E}evil\u{202C}\n")
        let m = DiffModel.parse(patch: text)
        #expect(m.hasHidden)
        let line = m.files[0].hunks[0].lines.first { $0.text.contains("evil") }
        #expect(line?.text == "added \u{202E}evil\u{202C}")
        // The display spans show the markers.
        let spans = InvisibleMarkers.mark(line?.text ?? "")
        #expect(spans.hasHidden && spans.spans.contains { $0.text == "⟦U+202E⟧" } && spans.spans.contains { $0.text == "⟦U+202C⟧" })
        // A hidden character in a path flags the model too.
        let pathy = Self.patch(adds: [1], dels: [0]).replacingOccurrences(of: "src/file0.swift", with: "src/fi\u{200B}le0.swift")
        #expect(DiffModel.parse(patch: pathy).hasHidden)
        #expect(!DiffModel.parse(patch: Self.patch(adds: [2], dels: [1])).hasHidden)
    }
}
