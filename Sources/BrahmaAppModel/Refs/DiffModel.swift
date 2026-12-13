import Foundation
import BrahmaCore

/// One line of a unified diff hunk, with its old and new line numbers.
public struct DiffLine: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case add, del, ctx }

    public var kind: Kind
    /// The line without its `+`/`-`/space prefix and without one trailing CR (`ChangesPatch.lineText`, the engine's one rule — the
    /// text a comment's `lineHash` is taken over); agent-controlled: `Text(verbatim:)`, markers for hidden characters.
    public var text: String
    public var oldNo: Int?
    public var newNo: Int?
    /// Item 16 / M-4: the raw line ended in CR (a CRLF file); the view marks it (`highlighted`).
    public var endsWithCR: Bool = false

    public init(kind: Kind, text: String, oldNo: Int?, newNo: Int?, endsWithCR: Bool = false) {
        self.kind = kind; self.text = text; self.oldNo = oldNo; self.newNo = newNo; self.endsWithCR = endsWithCR
    }
}

public struct DiffHunk: Equatable, Sendable {
    /// The `@@ … @@` line as written (agent-controlled).
    public var header: String
    /// N3-1: the numbers the hunk's first old and new lines take, read from `header` by the engine's one reading
    /// (`DiffAnchoring.starts`); `ChangesTabModel.verify` checks them against the engine's.
    public var oldStart: Int
    public var newStart: Int
    public var lines: [DiffLine]

    public init(header: String, oldStart: Int, newStart: Int, lines: [DiffLine]) {
        self.header = header; self.oldStart = oldStart; self.newStart = newStart; self.lines = lines
    }
}

public struct DiffFile: Equatable, Sendable {
    /// What `displayPath` shows when the decoded path holds a stored value.
    public static let withheldPath = "[path withheld]"

    /// The path as the patch spells it, C-quoting decoded (N-4: it may hold bidi or control characters, flagged in `hasHidden`). It
    /// is the file's identity against the engine's sections (`ChangesSnapshot.sectionPaths`) and is NEVER rendered raw: a view
    /// shows `displayPath` (or, in the CHANGES tab, the engine's `ChangedFile.path` / `ChangedFileRow.path`).
    public var path: String
    /// Set for a rename (decoded like `path`; never rendered raw).
    public var oldPath: String?
    /// R2-3 (Ruling 55): `path` decoded FIRST, then gated as its final display string (`TextGate.final`: display form, at most
    /// 512 characters) — `withheldPath` when it holds a stored value. The only path a view may draw for a parsed diff.
    public var displayPath: String = DiffFile.withheldPath
    /// `oldPath` the same way (nil when not a rename).
    public var displayOldPath: String?
    public var added: Int
    public var removed: Int
    public var hunks: [DiffHunk]

    public init(path: String, oldPath: String? = nil, added: Int = 0, removed: Int = 0, hunks: [DiffHunk] = []) {
        self.path = path; self.oldPath = oldPath; self.added = added; self.removed = removed; self.hunks = hunks
    }
}

/// A unified patch parsed for `DiffView` (collab design §1.3): files, hunks and lines with numbers, the totals, a flag for hidden
/// characters anywhere in it, and whether the parse stopped at `maxLines` hunk lines. There is no second diff engine: the
/// patch comes from C1a's `SafeGit` (`worktreeDiff`, `diff`, `show`).
public struct DiffModel: Equatable, Sendable {
    public static let defaultMaxLines = 5_000
    /// Item 27 (C6 M1): files kept at most (the engine's own cap); a patch with more is cut there (`truncated`).
    public static let maxFiles = ChangesLimits.maxFiles
    /// The display cap of a path (the engine's, for `ChangedFile.path`).
    public static let maxDisplayPath = 512

    public var files: [DiffFile]
    public var added: Int
    public var removed: Int
    public var hasHidden: Bool
    public var truncated: Bool

    public init(files: [DiffFile] = [], added: Int = 0, removed: Int = 0, hasHidden: Bool = false, truncated: Bool = false) {
        self.files = files; self.added = added; self.removed = removed; self.hasHidden = hasHidden; self.truncated = truncated
    }

    /// `"+120 −34 · 6 files"` (U+2212 minus).
    public var statLine: String {
        "+\(added) \u{2212}\(removed) · \(files.count) \(files.count == 1 ? "file" : "files")"
    }

    /// Parses `patch` (`git diff` / `git show` output): `diff --git`, the header lines (status and path by the engine's one reading,
    /// `ChangesPatch.applyHeaderLine`; `rename from` for `oldPath`), `@@` hunks, `+`/`-`/` ` lines; `\ No newline at end of file`
    /// and anything else is skipped. At most `maxLines` hunk lines and `maxFiles` files are kept (`truncated`). Item 16: the lines
    /// are the engine's (`ChangesPatch.lines`, by scalar `\n`), the text of each the engine's (`lineText`), so there is no second
    /// reading of a patch anywhere. R2-3: `gate` (the reader's known values) gates each decoded path as its final display string.
    public static func parse(patch: String, gate: GlobalSearch.TextGate, maxLines: Int = defaultMaxLines) -> DiffModel {
        var model = DiffModel()
        var file: DiffFile?
        var hunk: DiffHunk?
        var status = "M", binary = false
        var oldNo = 0, newNo = 0
        var kept = 0

        func closeHunk() {
            if let h = hunk { file?.hunks.append(h) }
            hunk = nil
        }
        func closeFile() {
            closeHunk()
            if var f = file {
                // R2-3: decoded first (above), then the final display strings gated — nothing changes them after this.
                f.displayPath = gate.final(f.path, max: Self.maxDisplayPath) ?? DiffFile.withheldPath
                f.displayOldPath = f.oldPath.map { gate.final($0, max: Self.maxDisplayPath) ?? DiffFile.withheldPath }
                model.files.append(f)
                model.added += f.added
                model.removed += f.removed
            }
            file = nil
        }
        func noteHidden(_ s: String) { if !model.hasHidden, InvisibleMarkers.holdsHidden(s) { model.hasHidden = true } }

        for line in ChangesPatch.lines(patch) {
            if line.hasPrefix("diff --git ") {
                closeFile()
                // Item 27 (C6 M1): the file count is capped like the engine's; the rest is a cut.
                if model.files.count >= Self.maxFiles {
                    model.truncated = true
                    break
                }
                // C6b I-1: the path exactly as the engine's `ChangesPatch` reads it (C-quoting decoded, a space never a rename). N-4: the
                // DECODED path is what is checked for hidden characters (an escape may spell a bidi or control character).
                let path = ChangesPatch.pathFromGitLine(line)
                file = DiffFile(path: path)
                status = "M"
                binary = false
                noteHidden(line)
                noteHidden(path)
                continue
            }
            guard var f = file else { continue }
            let marker = ChangesPatch.marker(line)
            if hunk == nil, marker != .hunkHeader {
                // The header region (before the first `@@`): status and path by the engine's one reading; `rename from` is the app's
                // old path (shown, never part of the identity).
                var path = f.path
                ChangesPatch.applyHeaderLine(line, path: &path, status: &status, binary: &binary)
                if path != f.path {
                    f.path = path
                    noteHidden(path)
                }
                if line.hasPrefix("rename from ") {
                    let old = Self.gitName(String(line.dropFirst("rename from ".count)))
                    f.oldPath = old
                    noteHidden(old)
                }
                noteHidden(line)
                file = f
                continue
            }
            if marker == .hunkHeader {
                closeHunk()
                // N3-1: the engine's one header reading (`DiffAnchoring.starts`): never the function context after ` @@`.
                let (o, n) = DiffAnchoring.starts(line)
                oldNo = o
                newNo = n
                hunk = DiffHunk(header: line, oldStart: o, newStart: n, lines: [])
                noteHidden(line)
                continue
            }
            // R2-1: the engine's one classification rule (`ChangesPatch.marker`: the first unicode scalar).
            guard hunk != nil, marker != .other else { continue }
            if kept >= maxLines {
                model.truncated = true
                break
            }
            let text = ChangesPatch.lineText(line)
            let crlf = line.unicodeScalars.last == "\r"
            switch marker {
            case .add:
                hunk?.lines.append(DiffLine(kind: .add, text: text, oldNo: nil, newNo: newNo, endsWithCR: crlf))
                newNo += 1
                f.added += 1
            case .del:
                hunk?.lines.append(DiffLine(kind: .del, text: text, oldNo: oldNo, newNo: nil, endsWithCR: crlf))
                oldNo += 1
                f.removed += 1
            case .context:
                hunk?.lines.append(DiffLine(kind: .ctx, text: text, oldNo: oldNo, newNo: newNo, endsWithCR: crlf))
                oldNo += 1
                newNo += 1
            case .hunkHeader, .note, .other:
                // `\ No newline at end of file` (a header was read above; an unknown line never gets here).
                file = f
                continue
            }
            file = f
            kept += 1
            noteHidden(text)
        }
        closeFile()
        return model
    }

    /// A `rename from` / `rename to` name as git writes it (possibly C-quoted), read by the engine's rule; a malformed quote keeps
    /// the text as written.
    static func gitName(_ s: String) -> String {
        ChangesPatch.prefixedPath(s, "") ?? s
    }

}

// MARK: - Presentation (Plan C Task C6b)

/// One row of the split view: a deletion beside the addition it pairs with, a context line on both sides, or one side alone.
public struct SplitRow: Equatable, Sendable {
    public var left: DiffLine?
    public var right: DiffLine?
    /// The hunk the row belongs to (the view draws the hunk header above its first row).
    public var hunk: Int

    public init(left: DiffLine?, right: DiffLine?, hunk: Int = 0) { self.left = left; self.right = right; self.hunk = hunk }
}

/// A row of the unified view with folded context: a hunk line by index, or a fold standing for `count` unchanged lines.
public enum DiffRowItem: Hashable, Sendable {
    case line(file: Int, hunk: Int, index: Int)
    /// `"⋯ <count> unchanged lines"`; `range` indexes the hunk's lines it stands for. Expandable (`collapsed(context:expanded:)`).
    case fold(file: Int, hunk: Int, range: Range<Int>, count: Int)

    /// The fold's label.
    public static func foldText(_ count: Int) -> String { "\u{22EF} \(count) unchanged \(count == 1 ? "line" : "lines")" }
    /// Plan G12a: the fold line and its accessibility label as engine text.
    public static func shownFoldText(_ count: Int) -> Shown { count == 1 ? .engine("\u{22EF} 1 unchanged line") : .engine("\u{22EF} \(count) unchanged lines") }
    public static func shownExpandLabel(_ count: Int) -> Shown {
        count == 1 ? .engine("Expand \u{22EF} 1 unchanged line") : .engine("Expand \u{22EF} \(count) unchanged lines")
    }
}

/// The first line of a run of changes: where ⌥↓ / ⌥↑ stop. `line` indexes the hunk's lines.
public struct DiffStop: Equatable, Sendable {
    public var file: Int
    public var hunk: Int
    public var line: Int

    public init(file: Int, hunk: Int, line: Int) { self.file = file; self.hunk = hunk; self.line = line }
}

extension DiffModel {
    /// The split view's rows of file `file` across its hunks: a run of deletions pairs line by line with the run of additions
    /// that follows it; the extra lines of the longer run pair with nil; a context line sits on both sides. An unknown file
    /// index is empty.
    public func splitRows(file: Int) -> [SplitRow] {
        guard files.indices.contains(file) else { return [] }
        var rows: [SplitRow] = []
        for (h, hunk) in files[file].hunks.enumerated() {
            let lines = hunk.lines
            var i = 0
            while i < lines.count {
                if lines[i].kind == .ctx {
                    rows.append(SplitRow(left: lines[i], right: lines[i], hunk: h))
                    i += 1
                    continue
                }
                var dels: [DiffLine] = [], adds: [DiffLine] = []
                while i < lines.count, lines[i].kind == .del { dels.append(lines[i]); i += 1 }
                while i < lines.count, lines[i].kind == .add { adds.append(lines[i]); i += 1 }
                for n in 0..<max(dels.count, adds.count) {
                    rows.append(SplitRow(left: n < dels.count ? dels[n] : nil, right: n < adds.count ? adds[n] : nil, hunk: h))
                }
            }
        }
        return rows
    }

    /// The unified rows of every file with the unchanged runs longer than 2 × `context` folded to `context` lines on each side
    /// and one `fold` item for the rest; a fold named in `expanded` shows its lines in place.
    public func collapsed(context: Int = 3, expanded: Set<DiffRowItem> = []) -> [DiffRowItem] {
        // M-5: a caller's context is clamped (negative → 0; huge → never folds) so `2 * context` and the ranges stay sound.
        let context = min(max(context, 0), Self.maxContext)
        var out: [DiffRowItem] = []
        for (f, file) in files.enumerated() {
            for (h, hunk) in file.hunks.enumerated() {
                let lines = hunk.lines
                var i = 0
                while i < lines.count {
                    guard lines[i].kind == .ctx else {
                        out.append(.line(file: f, hunk: h, index: i))
                        i += 1
                        continue
                    }
                    var end = i
                    while end < lines.count, lines[end].kind == .ctx { end += 1 }
                    let run = end - i
                    if run > 2 * context {
                        let range = (i + context)..<(end - context)
                        let fold = DiffRowItem.fold(file: f, hunk: h, range: range, count: range.count)
                        for n in i..<range.lowerBound { out.append(.line(file: f, hunk: h, index: n)) }
                        if expanded.contains(fold) {
                            for n in range { out.append(.line(file: f, hunk: h, index: n)) }
                        } else {
                            out.append(fold)
                        }
                        for n in range.upperBound..<end { out.append(.line(file: f, hunk: h, index: n)) }
                    } else {
                        for n in i..<end { out.append(.line(file: f, hunk: h, index: n)) }
                    }
                    i = end
                }
            }
        }
        return out
    }

    /// The largest `context` `collapsed` honours (more than any hunk the engine emits).
    public static let maxContext = 1_000

    /// The first line of every run of changes, in file and hunk order.
    public var changeStops: [DiffStop] {
        var out: [DiffStop] = []
        for (f, file) in files.enumerated() {
            for (h, hunk) in file.hunks.enumerated() {
                var inRun = false
                for (i, line) in hunk.lines.enumerated() {
                    if line.kind == .ctx { inRun = false; continue }
                    if !inRun { out.append(DiffStop(file: f, hunk: h, line: i)); inRun = true }
                }
            }
        }
        return out
    }

    /// Every hunk line of file `file` through `CodeHighlighter` with the file's language (each hunk lexed as one text, so a
    /// string or comment state carries across its lines), invisible characters as markers; one span row per line in hunk
    /// order, never more than `defaultMaxLines`.
    public func highlighted(file: Int) -> [[CodeSpan]] {
        guard files.indices.contains(file) else { return [] }
        let language = CodeLanguage.detect(path: files[file].path)
        var out: [[CodeSpan]] = []
        for hunk in files[file].hunks {
            guard !hunk.lines.isEmpty else { continue }
            let room = Self.defaultMaxLines - out.count
            guard room > 0 else { break }
            let lines = Array(hunk.lines.prefix(room))
            var spans = Array(CodeHighlighter.highlight(lines.map(\.text).joined(separator: "\n"), language: language).prefix(lines.count))
            // M-4 / item 16: the CR line ending (`endsWithCR`; the text itself no longer carries it) is shown as its marker, so a CRLF file
            // shows it; the highlighter's own split drops one more trailing CR of a `\r\r` line, put back the same way.
            for (i, line) in lines.enumerated() where i < spans.count && (line.endsWithCR || line.text.unicodeScalars.last == "\r") {
                spans[i].append(CodeSpan(text: InvisibleMarkers.marker("\r"), kind: .plain, hidden: true))
            }
            // `highlight` yields one row per line of its input (a trailing newline would add an empty one; none is given).
            out.append(contentsOf: spans)
        }
        return out
    }
}
