import Foundation
import BrahmaCore

public enum SafeMarkdownError: Error, Equatable, Sendable {
    case outsideWorkspace
    case tooLarge
    case notText
    case notFound
}

extension SafeMarkdownError {
    public var message: String {
        switch self {
        case .outsideWorkspace: "This document is outside the company workspace, so Brahma won't open it."
        case .tooLarge: "This document is too large to show here."
        case .notText: "This document isn't text Brahma can show."
        case .notFound: "This document can't be found."
        }
    }
}

/// Renders agent-written Markdown without letting it do anything: links become plain text, images are never fetched,
/// and HTML stays literal text. Headings, lists, emphasis and code keep their presentation attributes.
public enum SafeMarkdown {
    public static let maxBytes = 200_000
    public static let imageNote = "[image not shown]"

    /// Ruling FW-B6-6: whether `markdown` holds a stored value as written OR as it renders. Markup (bold, a link, an escape, an
    /// entity) can split a value the raw check misses and the rendered text shows whole, so both are gated.
    public static func holdsSecret(_ markdown: String, gate: GlobalSearch.TextGate) -> Bool {
        gate.holdsSecret(markdown) || gate.holdsSecret(String(render(markdown).characters))
    }

    /// Ruling FW-B6-6: the one way the app renders Markdown: nil when the raw or the rendered text holds a stored value.
    public static func renderGated(_ markdown: String, gate: GlobalSearch.TextGate) -> AttributedString? {
        let rendered = render(markdown)
        return gate.holdsSecret(markdown) || gate.holdsSecret(String(rendered.characters)) ? nil : marked(rendered)
    }

    /// Ruling FW-B6-7: every hidden or bidi character of rendered text (`InvisibleMarkers.isHidden`, line breaks aside) as its
    /// `⟦U+XXXX⟧` marker, each run keeping its attributes: nothing the renderer shows can reorder or hide text. Applied after the
    /// gate (which checks the unmarked text).
    static func marked(_ rendered: AttributedString) -> AttributedString {
        func hidden(_ s: Unicode.Scalar) -> Bool { s.value != 0x0A && InvisibleMarkers.isHidden(s) }
        var out = AttributedString()
        for run in rendered.runs {
            let piece = String(rendered[run.range].characters)
            guard piece.unicodeScalars.contains(where: hidden) else { out += AttributedString(rendered[run.range]); continue }
            var text = ""
            for s in piece.unicodeScalars { if hidden(s) { text += InvisibleMarkers.marker(s) } else { text.unicodeScalars.append(s) } }
            out += AttributedString(text, attributes: run.attributes)
        }
        return out
    }

    /// Ruling FW-B6-6: renders text the model has ALREADY gated raw and rendered (`SafeMarkdown.holdsSecret`): a KB page's
    /// `RefBodies.kbMarkdown` and a Handbook section of `HandbookPresentation.blocks(_:gate:)`, withheld whole when either
    /// form held a value. Any other text goes through `renderGated`.
    public static func renderPrechecked(_ markdown: String) -> AttributedString { marked(render(markdown)) }

    /// Ungated rendering: internal, so no app view can skip the gate (`renderGated`, `holdsSecret`).
    static func render(_ markdown: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false, interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)
        guard let parsed = try? AttributedString(markdown: markdown, options: options) else { return AttributedString(markdown) }
        var out = AttributedString()
        var lastBlock: Int?
        var lastItem: Int?
        for run in parsed.runs {
            var piece = AttributedString(parsed[run.range])
            let components = run.presentationIntent?.components ?? []
            let block = components.first?.identity
            // The parser leaves the blocks run together; put each on its own line, with a marker for list items.
            if let block, let previous = lastBlock, block != previous { out.append(AttributedString("\n")) }
            if let block, block != lastBlock {
                if let item = components.first(where: {
                    if case .listItem = $0.kind { return true } else { return false }
                }), item.identity != lastItem {
                    lastItem = item.identity
                    let ordered = components.contains { if case .orderedList = $0.kind { return true } else { return false } }
                    var ordinal = 1
                    if case .listItem(let n) = item.kind { ordinal = n }
                    out.append(AttributedString(ordered ? "\(ordinal). " : "• "))
                }
            }
            if block != nil { lastBlock = block }
            if run.imageURL != nil {
                let alt = String(parsed[run.range].characters)
                piece = AttributedString(alt.isEmpty ? imageNote : "\(alt) \(imageNote)")
            }
            piece.link = nil
            piece.imageURL = nil
            out.append(piece)
        }
        return out
    }

    /// Reads `documentPath` (relative to the workspace, or absolute) with symlinks followed, requires it to lie inside the
    /// workspace and to be a small regular text file, and renders it. Ruling FW-B6-8 (2): ungated, so internal (tests only);
    /// the app reads a document with `loadText` and renders it through `renderGated`.
    static func load(documentPath: String, workspace: String) -> Result<AttributedString, SafeMarkdownError> {
        loadText(documentPath: documentPath, workspace: workspace).map { marked(render($0)) }
    }

    /// The document's text under the same checks as `load` (inside the workspace, a regular file, size-capped, UTF-8, no NUL):
    /// re-review 2, I-A gates it against the stored values before it is rendered.
    public static func loadText(documentPath: String, workspace: String) -> Result<String, SafeMarkdownError> {
        let trimmed = documentPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("\0") else { return .failure(.notFound) }
        let root = URL(fileURLWithPath: workspace).standardizedFileURL.resolvingSymlinksInPath()
        let candidate = PathBytes.isAbsolute(trimmed) ? URL(fileURLWithPath: trimmed) : URL(fileURLWithPath: workspace).appending(path: trimmed)
        let resolved = candidate.standardizedFileURL.resolvingSymlinksInPath()
        // Plan S combine (minor): a workspace that is `/` (empty, or a link to `/`) holds nothing; by bytes it would hold
        // every absolute path.
        guard !PathBytes.equal(root.path, "/"), PathBytes.hasPrefix(resolved.path, dir: root.path),
              !PathBytes.equal(resolved.path, root.path) else {
            return .failure(.outsideWorkspace)
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory) else { return .failure(.notFound) }
        guard !isDirectory.boolValue else { return .failure(.notText) }
        // Opened non-blocking and checked with fstat so a FIFO or device is never read.
        let fd = open(resolved.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return .failure(.notFound) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { close(fd); return .failure(.notText) }
        guard info.st_size <= maxBytes else { close(fd); return .failure(.tooLarge) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard let data = try? handle.read(upToCount: maxBytes + 1) else { return .failure(.notFound) }
        guard data.count <= maxBytes else { return .failure(.tooLarge) }
        guard !data.contains(0), let text = String(data: data, encoding: .utf8) else { return .failure(.notText) }
        return .success(text)
    }
}
