import Foundation

// Plan S Task S11: moved from BrahmaCore's `Model/FileKinds.swift` into the kernel, so the helper's `stageCopy` applies 4a's
// kind, sniff and cap rules itself (BrahmaCore re-exports the kernel, so every caller names them as before).

/// The kinds of file Brahma knows: what an owner can drop as a resource (ML) and what can be published as an artifact (4a).
/// ML owns this table; 4a consumes it unchanged. Anything not in it (a `.zip` included: archives are handled by the caller)
/// is not a known kind.
public enum ArtifactKind: String, Codable, CaseIterable, Sendable {
    case html, markdown, pdf, image, video, table, spreadsheet, document, model3d, cad, text, code

    /// Streaming playlists: refused, since the media they name lives elsewhere (artifacts: "publish the video file";
    /// resources: "add the video file").
    public static let playlistExtensions = ["m3u8", "m3u", "mpd", "pls"]

    /// Extensions refused as executables (or installers, scripts that run on open, and code bundles): ML's
    /// `ResourcePolicy.refusedExt`, kept here so the helper's `stageCopy` refuses them inside a published folder (Plan S S11).
    public static let executableExtensions: Set<String> = [
        "app", "pkg", "dmg", "exe", "msi", "dylib", "so", "bundle", "kext", "command", "tool", "workflow", "scpt",
        "applescript", "jar", "apk", "ipa", "deb", "rpm",
    ]

    /// The kind of a file name, by its lowercased extension (`ext(of:)`); nil for anything not in the table.
    public static func from(fileName: String) -> ArtifactKind? { from(ext: ext(of: fileName)) }

    /// The kind of a lowercased extension; nil for anything not in the table.
    public static func from(ext: String) -> ArtifactKind? { extensionTable[ext.lowercased()]?.kind }

    /// The extension of a file name, folded as the volume compares names (`PathFold`; lower case for ASCII): what follows the
    /// last dot. A dotfile with no other dot is its own extension (`.env` → `env`); a name without a dot, or ending in one,
    /// has none (`""`).
    public static func ext(of fileName: String) -> String {
        let name = PathBytes.components(fileName, omittingEmpty: false).last ?? fileName
        guard let dot = name.lastIndex(of: ".") else { return "" }
        return PathFold.fold(String(name[name.index(after: dot)...]))
    }

    /// Whether files of this kind are text as a whole kind. Some extensions of other kinds are text too (svg, and the text 3D
    /// formats): `isText(ext:)` answers per file.
    public var isText: Bool {
        switch self {
        case .html, .markdown, .table, .text, .code: true
        case .pdf, .image, .video, .spreadsheet, .document, .model3d, .cad: false
        }
    }

    /// Whether a file with this extension is text (scanned for secret patterns, indexed as text): the text kinds, plus `svg`
    /// and the text 3D formats (`gltf`, `usda`, `obj`, `dae`). False for anything not in the table.
    public static func isText(ext: String) -> Bool {
        guard let row = extensionTable[ext.lowercased()] else { return false }
        return row.isText
    }

    /// Whether files with this extension are zip containers (docx, xlsx, pptx, key, pages, numbers, usdz). Their archive
    /// gets every check a dropped `.zip` gets, so a renamed bomb is still a bomb.
    public static func isZipContainer(ext: String) -> Bool { extensionTable[ext.lowercased()]?.sniff == .zip }

    /// How the first bytes of a file are checked against its extension (`ArtifactSniffer`).
    package enum Sniff: Sendable {
        case text, svg, pdf, png, jpeg, gif, webp, heic, tiff, mp4, mov, zip, cfb, rtf, glb, usdc, extensionOnly
    }

    package static let extensionTable: [String: (kind: ArtifactKind, sniff: Sniff, isText: Bool)] = {
        var t: [String: (kind: ArtifactKind, sniff: Sniff, isText: Bool)] = [:]
        func add(_ kind: ArtifactKind, _ sniff: Sniff, _ isText: Bool, _ exts: String...) {
            for e in exts { t[e] = (kind, sniff, isText) }
        }
        add(.html, .text, true, "html", "htm")
        add(.markdown, .text, true, "md", "markdown")
        add(.pdf, .pdf, false, "pdf")
        add(.image, .png, false, "png")
        add(.image, .jpeg, false, "jpg", "jpeg")
        add(.image, .gif, false, "gif")
        add(.image, .webp, false, "webp")
        add(.image, .heic, false, "heic")
        add(.image, .tiff, false, "tiff", "tif")
        add(.image, .svg, true, "svg")
        add(.video, .mp4, false, "mp4", "m4v")
        add(.video, .mov, false, "mov")
        add(.table, .text, true, "csv", "tsv")
        add(.spreadsheet, .zip, false, "xlsx", "numbers")
        add(.spreadsheet, .cfb, false, "xls")
        add(.document, .zip, false, "docx", "pptx", "key", "pages")
        add(.document, .cfb, false, "doc", "ppt", "msg")
        add(.document, .rtf, false, "rtf")
        add(.model3d, .text, true, "gltf", "usda", "obj", "dae")
        add(.model3d, .glb, false, "glb")
        add(.model3d, .usdc, false, "usdc")
        add(.model3d, .zip, false, "usdz")
        add(.model3d, .extensionOnly, false, "stl", "usd")
        add(.cad, .text, false, "step", "stp", "iges", "igs")
        add(.text, .text, true, "txt", "json", "yaml", "yml", "log", "eml")
        add(.code, .text, true, "swift", "ts", "tsx", "js", "jsx", "mjs", "cjs", "py", "rb", "go", "rs", "java", "kt", "c", "h",
            "cc", "cpp", "hpp", "m", "mm", "cs", "php", "sh", "zsh", "bash", "sql", "toml", "ini", "xml", "css", "scss", "env",
            "cfg", "conf")
        return t
    }()
}

/// Whether a file's first bytes match its extension. A mismatch is refused: `"the file's content doesn't match .<ext>"`.
public enum ArtifactSniffer {
    /// How many leading bytes the rules look at.
    public static let headBytes = 64

    public static func mismatch(ext: String) -> String { "the file's content doesn't match .\(ext)" }

    /// True when `head` (the first up-to-64 bytes) fits the rule for `ext` and `ext` is of `kind`. Unknown extensions never
    /// match.
    public static func matches(kind: ArtifactKind, ext: String, head: Data) -> Bool {
        guard let row = ArtifactKind.extensionTable[ext.lowercased()], row.kind == kind else { return false }
        return matches(row.sniff, Array(head.prefix(headBytes)))
    }

    /// A zip archive's first bytes: a local file header, or the end record of an empty archive.
    public static func isZip(_ head: Data) -> Bool {
        let h = Array(head.prefix(4))
        return h == [0x50, 0x4B, 0x03, 0x04] || h == [0x50, 0x4B, 0x05, 0x06]
    }

    /// The text rule: valid UTF-8 with no NUL byte. A multi-byte sequence cut off at the end is allowed only when `head` is
    /// the full 64 bytes (the cut is ours, not the file's).
    public static func isText(_ head: Data) -> Bool { isText(Array(head.prefix(headBytes))) }

    package static func isText(_ b: [UInt8]) -> Bool {
        let truncatedOK = b.count >= headBytes
        var i = 0
        while i < b.count {
            let c = b[i]
            if c == 0 { return false }
            if c < 0x80 { i += 1; continue }
            var len = 0, lo: UInt8 = 0x80, hi: UInt8 = 0xBF
            switch c {
            case 0xC2...0xDF: len = 2
            case 0xE0: len = 3; lo = 0xA0
            case 0xE1...0xEC, 0xEE...0xEF: len = 3
            case 0xED: len = 3; hi = 0x9F
            case 0xF0: len = 4; lo = 0x90
            case 0xF1...0xF3: len = 4
            case 0xF4: len = 4; hi = 0x8F
            default: return false
            }
            for k in 1..<len {
                guard i + k < b.count else { return truncatedOK }
                let n = b[i + k]
                let (l, h) = k == 1 ? (lo, hi) : (UInt8(0x80), UInt8(0xBF))
                if n < l || n > h { return false }
            }
            i += len
        }
        return true
    }

    private static func at(_ b: [UInt8], _ offset: Int, _ bytes: [UInt8]) -> Bool {
        b.count >= offset + bytes.count && Array(b[offset..<offset + bytes.count]) == bytes
    }

    private static func at(_ b: [UInt8], _ offset: Int, _ ascii: String) -> Bool { at(b, offset, Array(ascii.utf8)) }

    private static let cfb: [UInt8] = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]

    package static func matches(_ sniff: ArtifactKind.Sniff, _ b: [UInt8]) -> Bool {
        switch sniff {
        case .text: return isText(b)
        case .svg:
            guard isText(b) else { return false }
            var rest = b[...]
            if at(b, 0, [0xEF, 0xBB, 0xBF]) { rest = rest.dropFirst(3) }
            let trimmed = Array(rest.drop { $0 == 0x20 || $0 == 0x09 || $0 == 0x0A || $0 == 0x0D })
            return at(trimmed, 0, "<svg") || at(trimmed, 0, "<?xml")
        case .pdf: return at(b, 0, "%PDF-")
        case .png: return at(b, 0, [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        case .jpeg: return at(b, 0, [0xFF, 0xD8, 0xFF])
        case .gif: return at(b, 0, "GIF87a") || at(b, 0, "GIF89a")
        case .webp: return at(b, 0, "RIFF") && at(b, 8, "WEBP")
        case .heic: return at(b, 4, "ftyp") && ["heic", "heix", "mif1", "msf1"].contains { at(b, 8, $0) }
        case .tiff: return at(b, 0, [0x49, 0x49, 0x2A, 0x00]) || at(b, 0, [0x4D, 0x4D, 0x00, 0x2A])
        case .mp4: return at(b, 4, "ftyp")
        case .mov: return ["ftyp", "moov", "wide", "mdat", "free"].contains { at(b, 4, $0) }
        case .zip: return at(b, 0, [0x50, 0x4B, 0x03, 0x04])
        case .cfb: return at(b, 0, cfb)
        case .rtf: return at(b, 0, #"{\rtf"#)
        case .glb: return at(b, 0, "glTF")
        case .usdc: return at(b, 0, "PXR-USDC")
        case .extensionOnly: return true
        }
    }
}

/// Caps for what can be published or dropped.
public enum ArtifactPolicy {
    public static let maxFileBytes = 52_428_800
    public static let maxVideoBytes = 524_288_000
    public static let maxFolderBytes = 209_715_200
    public static let maxFiles = 500
    public static let titleMax = 120
    public static let companyQuotaBytes: Int64 = 2_147_483_648
    public static let publishesPerHour = 20
}
