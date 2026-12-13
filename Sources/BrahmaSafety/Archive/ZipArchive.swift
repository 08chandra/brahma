import Foundation

/// Plan S Task S12: the zip checks the engine and the helper share (moved from BrahmaCore: `ArchiveStats`, `ArchiveError`,
/// `ArchiveRatio` from `Model/FileKinds.swift`, `ZipInventory` from `Extensions/ExtensionImporter.swift` as `ZipDirectory`).
/// ML's archive caps (`ResourcePolicy` keeps them under its own names).
public enum ArchiveCaps {
    public static let maxUncompressed = 209_715_200
    public static let maxRatio = 100
    public static let maxEntries = 10_000
}

/// Why `ZipDirectory` refused an archive (the text ExtensionImporter shows).
public struct ZipDirectoryError: Error, Equatable, Sendable, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }

    /// A name as an error carries it: controls as spaces, at most 80 characters.
    static func flat(_ name: String) -> String {
        String(String.UnicodeScalarView(name.unicodeScalars.map { $0.value < 0x20 || $0.value == 0x7F ? " " : $0 }).prefix(80))
    }
}

/// The CRC-32 (ISO 3309, as zip and PNG use it).
public enum ZipCRC {
    static let table: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    public static func of(_ bytes: some Sequence<UInt8>) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in bytes { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }
}

/// What a zip archive's central directory says about it (`ArchiveRatio.stats`). Nothing is inflated.
public struct ArchiveStats: Equatable, Sendable {
    /// Total uncompressed bytes over the archive's size on disk.
    public var ratio: Double
    public var uncompressedBytes: Int64
    /// The entry count the archive declares (only the first `ArchiveCaps.maxEntries` records are read).
    public var entries: Int
    /// An entry whose external attributes carry the `S_IFLNK` file type.
    public var hasSymlink: Bool
    /// An entry name with a `..` component, a leading `/` or `\`, or a NUL byte.
    public var hasUnsafeName: Bool

    public init(ratio: Double, uncompressedBytes: Int64, entries: Int, hasSymlink: Bool, hasUnsafeName: Bool) {
        self.ratio = ratio; self.uncompressedBytes = uncompressedBytes; self.entries = entries
        self.hasSymlink = hasSymlink; self.hasUnsafeName = hasUnsafeName
    }
}

/// Why an archive is refused. `message` is the text the owner sees.
public enum ArchiveError: Error, Equatable, Sendable, CustomStringConvertible {
    /// More than 10 000 entries, a ratio over 100, or more than 200 MB uncompressed.
    case expandsTooMuch
    /// A symlink entry or an unsafe name.
    case unsafePaths
    /// No end-of-central-directory record, or records that do not fit the file or each other.
    case unreadable

    public var message: String {
        switch self {
        case .expandsTooMuch: "this archive expands too much"
        case .unsafePaths: "this archive contains unsafe paths"
        case .unreadable: "this archive can't be read"
        }
    }

    public var description: String { message }
}

/// Zip checks that read only the end-of-central-directory record (ZIP64 included), the central-directory records and each
/// entry's local header, never the entries' data, and stop after `ArchiveCaps.maxEntries` records.
public enum ArchiveRatio {
    /// The ratio, when the archive passes every limit; else throws `ArchiveError`.
    @discardableResult
    public static func check(url: URL) throws -> Double {
        let s = try stats(url: url)
        if let refusal = refusal(s) { throw refusal }
        return s.ratio
    }

    public static func stats(url: URL) throws -> ArchiveStats {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw ArchiveError.unreadable }
        defer { close(fd) }
        return try stats(fd: fd)
    }

    /// What `stats` means under `ArchiveCaps`: nil when the archive may be added.
    public static func refusal(_ s: ArchiveStats) -> ArchiveError? {
        if s.entries > ArchiveCaps.maxEntries || s.ratio > Double(ArchiveCaps.maxRatio)
            || s.uncompressedBytes > Int64(ArchiveCaps.maxUncompressed) {
            return .expandsTooMuch
        }
        if s.hasSymlink || s.hasUnsafeName { return .unsafePaths }
        return nil
    }

    /// The stats of the zip open at `fd` (read with `pread`; the descriptor's offset is untouched). Throws
    /// `ArchiveError.unreadable` for an archive whose records do not agree with each other, and `.unsafePaths` when a
    /// central record names a different file than its local header.
    /// - The end record is the last signature whose comment ends exactly at the end of the file.
    /// - The central directory is walked record by record to exactly its declared end, and must hold exactly the declared
    ///   number of records. Past `ArchiveCaps.maxEntries` records the walk stops and the stats report more entries
    ///   than the cap (refused as too many).
    /// - Every record's local header must carry the same name and the same sizes (a data-descriptor entry, bit 3 set in both,
    ///   may leave its local sizes zero), its data must end before the central directory, and no two entries' data may
    ///   overlap. Nothing is inflated.
    public static func stats(fd: Int32) throws -> ArchiveStats {
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { throw ArchiveError.unreadable }
        let size = Int64(st.st_size)
        guard size >= 22 else { throw ArchiveError.unreadable }

        let tailLength = Int(min(size, 22 + 65_535))
        let tailStart = size - Int64(tailLength)
        let tail = try readExactly(fd, at: tailStart, count: tailLength)
        // Exactly one end-record signature in the searched tail, and its comment ends exactly at the end of the file: no
        // reader can pick a different end record, and none hides in the comment.
        var signatures: [Int] = []
        for j in 0...(tail.count - 4) where tail[j] == 0x50 && tail[j + 1] == 0x4B && tail[j + 2] == 0x05 && tail[j + 3] == 0x06 {
            signatures.append(j)
        }
        guard signatures.count == 1, let eocd = signatures.first, eocd + 22 <= tail.count,
              eocd + 22 + Int(u16(tail, eocd + 20)) == tail.count else { throw ArchiveError.unreadable }
        let eocdAt = tailStart + Int64(eocd)
        let disk16 = u16(tail, eocd + 4), cdDisk16 = u16(tail, eocd + 6)
        let diskEntries16 = u16(tail, eocd + 8), entries16 = u16(tail, eocd + 10)
        let cdSize32 = u32(tail, eocd + 12), cdOffset32 = u32(tail, eocd + 16)
        let markers = disk16 == 0xFFFF || cdDisk16 == 0xFFFF || diskEntries16 == 0xFFFF || entries16 == 0xFFFF
            || cdSize32 == 0xFFFF_FFFF || cdOffset32 == 0xFFFF_FFFF

        // A ZIP64 locator right before the end record: some readers follow it whatever the end record says, so it must be
        // there exactly when the end record's markers call for it.
        let locatorAt = eocdAt - 20
        var locator: [UInt8] = []
        if locatorAt >= 0 { locator = try readExactly(fd, at: locatorAt, count: 20) }
        let hasLocator = locator.count == 20 && u32(locator, 0) == 0x0706_4b50
        guard hasLocator == markers else { throw ArchiveError.unreadable }

        var entries = UInt64(entries16), cdSize = UInt64(cdSize32), cdOffset = UInt64(cdOffset32)
        var cdMustEndAt = UInt64(eocdAt)          // the end record, or the ZIP64 end record
        if markers {
            // One disk only (the ZIP64 record on disk 0; 0 or 1 disks in total), and every 32-bit field that is not a
            // marker equal to its ZIP64 value.
            guard u32(locator, 4) == 0, u32(locator, 16) <= 1 else { throw ArchiveError.unreadable }
            // The ZIP64 end record has no extensible data (size field 44) and sits right before the locator, where
            // readers that ignore the locator's offset look for it.
            let z64At = u64(locator, 8)
            guard locatorAt >= 56, z64At == UInt64(locatorAt) - 56 else { throw ArchiveError.unreadable }
            let z64 = try readExactly(fd, at: Int64(z64At), count: 56)
            guard u32(z64, 0) == 0x0606_4b50, u64(z64, 4) == 44,
                  u32(z64, 16) == 0, u32(z64, 20) == 0, u64(z64, 24) == u64(z64, 32) else { throw ArchiveError.unreadable }
            entries = u64(z64, 32); cdSize = u64(z64, 40); cdOffset = u64(z64, 48)
            guard disk16 == 0xFFFF || disk16 == 0, cdDisk16 == 0xFFFF || cdDisk16 == 0,
                  diskEntries16 == 0xFFFF || UInt64(diskEntries16) == entries,
                  entries16 == 0xFFFF || UInt64(entries16) == entries,
                  cdSize32 == 0xFFFF_FFFF || UInt64(cdSize32) == cdSize,
                  cdOffset32 == 0xFFFF_FFFF || UInt64(cdOffset32) == cdOffset else { throw ArchiveError.unreadable }
            cdMustEndAt = z64At
        } else {
            guard disk16 == 0, cdDisk16 == 0, diskEntries16 == entries16 else { throw ArchiveError.unreadable }
        }
        // The central directory ends exactly where the end record (or the ZIP64 one) starts: nothing between them, and no
        // offset that only works once a reader adjusts for prepended bytes.
        guard cdOffset <= cdMustEndAt, cdSize == cdMustEndAt - cdOffset else { throw ArchiveError.unreadable }

        let declared = entries > UInt64(Int.max) ? Int.max : Int(entries)
        var uncompressed: Int64 = 0
        var hasSymlink = false, hasUnsafe = false
        var spans: [(start: UInt64, end: UInt64)] = []
        var seenKeys = Set<String>()
        var records = 0
        var at = Int64(cdOffset)
        let cdEnd = Int64(cdOffset + cdSize)
        func result(entries: Int) -> ArchiveStats {
            ArchiveStats(ratio: Double(uncompressed) / Double(max(size, 1)), uncompressedBytes: uncompressed, entries: entries,
                         hasSymlink: hasSymlink, hasUnsafeName: hasUnsafe)
        }
        while at < cdEnd {
            if records == ArchiveCaps.maxEntries { return result(entries: max(declared, records + 1)) }
            records += 1
            guard at + 46 <= cdEnd else { throw ArchiveError.unreadable }
            let h = try readExactly(fd, at: at, count: 46)
            guard u32(h, 0) == 0x0201_4b50, u16(h, 34) == 0 else { throw ArchiveError.unreadable }   // on disk 0 only
            let flags = u16(h, 8), method = u16(h, 10), crc = u32(h, 16)
            let nameLength = Int(u16(h, 28)), extraLength = Int(u16(h, 30)), commentLength = Int(u16(h, 32))
            let variable = nameLength + extraLength
            guard at + 46 + Int64(variable + commentLength) <= cdEnd else { throw ArchiveError.unreadable }
            let v = try readExactly(fd, at: at + 46, count: variable)
            let name = Array(v[0..<nameLength])
            let fields = try extraFields(Array(v[nameLength...]))
            var usize = UInt64(u32(h, 24)), csize = UInt64(u32(h, 20)), local = UInt64(u32(h, 42))
            let wanted = [usize == 0xFFFF_FFFF, csize == 0xFFFF_FFFF, local == 0xFFFF_FFFF]
            if wanted.contains(true) {
                var values = try zip64(fields, count: wanted.filter { $0 }.count)[...]
                if wanted[0] { usize = values.removeFirst() }
                if wanted[1] { csize = values.removeFirst() }
                if wanted[2] { local = values.removeFirst() }
            }
            let localEntry = try localHeader(fd, at: local, name: name, flags: flags, method: method, crc: crc,
                                             compressed: csize, uncompressed: usize, before: cdOffset)
            spans.append((local, localEntry.end))
            // Every name form an extractor might use (the header name, the central and local Unicode Paths) is checked
            // like the header name and must name the same file; no two entries may name the same file.
            var forms = [name]
            if let path = try unicodePath(fields) { forms.append(path) }
            if let path = localEntry.unicodePath { forms.append(path) }
            let key = nameKey(name)
            if forms.contains(where: { nameKey($0) != key }) {
                throw forms.contains(where: unsafe) ? ArchiveError.unsafePaths : ArchiveError.unreadable
            }
            if forms.contains(where: unsafe) { hasUnsafe = true }
            guard seenKeys.insert(key).inserted else { throw ArchiveError.unreadable }
            let (sum, overflow) = uncompressed.addingReportingOverflow(Int64(clamping: usize))
            uncompressed = overflow ? .max : sum
            let mode = (u32(h, 38) >> 16) & 0o170000
            if mode == 0o120000 { hasSymlink = true }
            at += 46 + Int64(variable + commentLength)
        }
        guard at == cdEnd, records == declared else { throw ArchiveError.unreadable }
        // The local entries tile the file from byte 0 to the central directory: no prepended bytes, no gap where a
        // streaming reader would find a header the central directory doesn't list, no overlap.
        spans.sort { $0.start < $1.start }
        var next: UInt64 = 0
        for span in spans {
            guard span.start == next else { throw ArchiveError.unreadable }
            next = span.end
        }
        guard next == cdOffset else { throw ArchiveError.unreadable }
        return result(entries: declared)
    }

    /// Checks the local header at `offset` against its central record (signature, name, data-descriptor bit, compression
    /// method, sizes, and the CRC when bit 3 is clear) and returns where the entry ends (header, data and, with bit 3, its
    /// data descriptor), which must be at or before `limit` (the central directory's start), with the local Unicode Path.
    private static func localHeader(_ fd: Int32, at offset: UInt64, name: [UInt8], flags: UInt16, method: UInt16, crc: UInt32,
                                    compressed: UInt64, uncompressed: UInt64, before limit: UInt64)
        throws -> (end: UInt64, unicodePath: [UInt8]?) {
        guard offset <= limit, limit - offset >= 30 else { throw ArchiveError.unreadable }
        let h = try readExactly(fd, at: Int64(offset), count: 30)
        guard u32(h, 0) == 0x0403_4b50 else { throw ArchiveError.unreadable }
        let localFlags = u16(h, 6)
        guard localFlags & 0x0008 == flags & 0x0008, u16(h, 8) == method else { throw ArchiveError.unreadable }
        let descriptor = localFlags & 0x0008 != 0
        guard descriptor || u32(h, 14) == crc else { throw ArchiveError.unreadable }
        let nameLength = Int(u16(h, 26)), extraLength = Int(u16(h, 28))
        let variableEnd = offset + 30 + UInt64(nameLength + extraLength)
        guard variableEnd <= limit else { throw ArchiveError.unreadable }
        let v = try readExactly(fd, at: Int64(offset) + 30, count: nameLength + extraLength)
        guard Array(v[0..<nameLength]) == name else { throw ArchiveError.unsafePaths }
        let fields = try extraFields(Array(v[nameLength...]))
        var localU = UInt64(u32(h, 22)), localC = UInt64(u32(h, 18))
        if localU == 0xFFFF_FFFF || localC == 0xFFFF_FFFF {
            // A local ZIP64 field carries both sizes.
            let values = try zip64(fields, count: 2)
            localU = values[0]; localC = values[1]
        }
        if descriptor {
            guard (localU == 0 && localC == 0) || (localU == uncompressed && localC == compressed) else {
                throw ArchiveError.unreadable
            }
        } else {
            guard localU == uncompressed, localC == compressed else { throw ArchiveError.unreadable }
        }
        guard compressed <= limit - variableEnd else { throw ArchiveError.unreadable }
        let dataEnd = variableEnd + compressed
        let path = try unicodePath(fields)
        guard descriptor else { return (dataEnd, path) }
        return (dataEnd + (try descriptorLength(fd, at: dataEnd, crc: crc, compressed: compressed,
                                                uncompressed: uncompressed, before: limit)), path)
    }

    /// The length of the data descriptor at `offset`: the first of its four forms (with or without the optional signature,
    /// 32- or 64-bit sizes, in that order) whose CRC and sizes are the central record's. None matching → unreadable.
    private static func descriptorLength(_ fd: Int32, at offset: UInt64, crc: UInt32, compressed: UInt64,
                                         uncompressed: UInt64, before limit: UInt64) throws -> UInt64 {
        let d = try readExactly(fd, at: Int64(offset), count: Int(min(24, limit - offset)))
        for (signed, wide) in [(true, false), (true, true), (false, false), (false, true)] {
            let start = signed ? 4 : 0
            let length = start + 4 + (wide ? 16 : 8)
            guard length <= d.count, !signed || u32(d, 0) == 0x0807_4b50, u32(d, start) == crc else { continue }
            let c = wide ? u64(d, start + 4) : UInt64(u32(d, start + 4))
            let u = wide ? u64(d, start + 12) : UInt64(u32(d, start + 8))
            if c == compressed && u == uncompressed { return UInt64(length) }
        }
        throw ArchiveError.unreadable
    }

    /// The fields of an extra block. A truncated or overrunning field, or more than one ZIP64 (0x0001) or Unicode Path
    /// (0x7075) field, is unreadable: readers disagree about which one counts.
    static func extraFields(_ extra: [UInt8]) throws -> [(id: UInt16, data: [UInt8])] {
        var out: [(id: UInt16, data: [UInt8])] = []
        var i = 0
        while i < extra.count {
            guard i + 4 <= extra.count else { throw ArchiveError.unreadable }
            let id = u16(extra, i), length = Int(u16(extra, i + 2))
            guard i + 4 + length <= extra.count else { throw ArchiveError.unreadable }
            out.append((id, Array(extra[(i + 4)..<(i + 4 + length)])))
            i += 4 + length
        }
        guard out.filter({ $0.id == 0x0001 }).count <= 1, out.filter({ $0.id == 0x7075 }).count <= 1 else {
            throw ArchiveError.unreadable
        }
        return out
    }

    /// The UTF-8 name of the Info-ZIP Unicode Path field (0x7075: version 1, the CRC-32 of the header name, the name), if
    /// any. A malformed one is unreadable; its CRC is not trusted either way (the path must name the header's file).
    static func unicodePath(_ fields: [(id: UInt16, data: [UInt8])]) throws -> [UInt8]? {
        guard let field = fields.first(where: { $0.id == 0x7075 }) else { return nil }
        guard field.data.count >= 5, field.data[0] == 1 else { throw ArchiveError.unreadable }
        return Array(field.data[5...])
    }

    /// An entry name as the name check sees it: split on `/` and `\`, empty and `.` parts dropped, joined with `/`.
    static func normalized(_ name: [UInt8]) -> [UInt8] {
        let parts = name.split { $0 == UInt8(ascii: "/") || $0 == UInt8(ascii: "\\") }
            .filter { $0.count != 1 || $0.first != UInt8(ascii: ".") }
        return Array(parts.map(Array.init).joined(separator: [UInt8(ascii: "/")]))
    }

    /// The file an entry name lands on: `normalized`, then NFC and case-folded (a case-insensitive file system, or NFD
    /// against NFC, would put two such names on one file).
    static func nameKey(_ name: [UInt8]) -> String {
        String(decoding: normalized(name), as: UTF8.self).precomposedStringWithCanonicalMapping
            .folding(options: [.caseInsensitive], locale: nil).precomposedStringWithCanonicalMapping
    }

    /// The first `count` 64-bit values of the ZIP64 extended-information field (0x0001): the uncompressed size, compressed
    /// size and local-header offset, each present only when its 32-bit field is 0xFFFFFFFF, in that order.
    private static func zip64(_ fields: [(id: UInt16, data: [UInt8])], count: Int) throws -> [UInt64] {
        guard let field = fields.first(where: { $0.id == 0x0001 }), field.data.count >= count * 8 else {
            throw ArchiveError.unreadable
        }
        return (0..<count).map { u64(field.data, $0 * 8) }
    }

    /// `..` as a path component, a leading `/` or `\`, or a NUL byte.
    static func unsafe(_ name: [UInt8]) -> Bool {
        if name.contains(0) { return true }
        if let first = name.first, first == UInt8(ascii: "/") || first == UInt8(ascii: "\\") { return true }
        let parts = name.split(omittingEmptySubsequences: false) { $0 == UInt8(ascii: "/") || $0 == UInt8(ascii: "\\") }
        return parts.contains { Array($0) == [UInt8(ascii: "."), UInt8(ascii: ".")] }
    }

    private static func u16(_ b: [UInt8], _ i: Int) -> UInt16 { UInt16(b[i]) | UInt16(b[i + 1]) << 8 }
    private static func u32(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
    }
    private static func u64(_ b: [UInt8], _ i: Int) -> UInt64 { UInt64(u32(b, i)) | UInt64(u32(b, i + 4)) << 32 }

    private static func readExactly(_ fd: Int32, at offset: Int64, count: Int) throws -> [UInt8] {
        guard count > 0 else { return [] }
        var buffer = [UInt8](repeating: 0, count: count)
        var got = 0
        while got < count {
            let n = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress! + got, count - got, off_t(offset) + off_t(got)) }
            if n < 0 { if errno == EINTR { continue }; throw ArchiveError.unreadable }
            if n == 0 { throw ArchiveError.unreadable }
            got += n
        }
        return buffer
    }
}

/// A reader of a zip's central directory: the entries' names, sizes and kinds, never their data (Plan S Task S12: moved from
/// BrahmaCore's `ZipInventory`, unchanged but for its error type).
public enum ZipDirectory {
    public struct Entry: Equatable, Sendable {
        public var name: String
        public var compressedSize: Int
        public var uncompressedSize: Int
        public var isSymlink: Bool
        public var isDirectory: Bool
        /// The central directory's compression method and general-purpose flags (bit 0: encrypted), and the local header's
        /// flags. Read by Plan C's `ArchiveMemberScan`; no other caller uses them.
        public var method: Int = 0
        public var flags: Int = 0
        public var localFlags: Int = 0
        /// The central directory's CRC-32 of the entry's data (C2b fix round 4: the sandboxed unzip's output is checked
        /// against it).
        public var crc: UInt32 = 0

        public init(name: String, compressedSize: Int, uncompressedSize: Int, isSymlink: Bool, isDirectory: Bool, method: Int = 0,
                    flags: Int = 0, localFlags: Int = 0, crc: UInt32 = 0) {
            self.name = name; self.compressedSize = compressedSize; self.uncompressedSize = uncompressedSize; self.isSymlink = isSymlink
            self.isDirectory = isDirectory; self.method = method; self.flags = flags; self.localFlags = localFlags; self.crc = crc
        }
    }

    public static func entries(of data: Data) throws -> [Entry] {
        // Read in place (S12 review minor 2: a mapped held copy is never copied whole), indexed from 0.
        let bytes = data.startIndex == 0 ? data : Data(data)
        func u16(_ i: Int) -> Int { Int(bytes[i]) | Int(bytes[i + 1]) << 8 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
        // The end-of-central-directory record: signature 0x06054b50 within the last 64 KB + 22 bytes.
        guard bytes.count >= 22 else { throw ZipDirectoryError("not a zip archive") }
        var eocd = -1
        var i = bytes.count - 22
        let floor = max(0, bytes.count - 22 - 65535)
        while i >= floor {
            if bytes[i] == 0x50, bytes[i + 1] == 0x4b, bytes[i + 2] == 0x05, bytes[i + 3] == 0x06 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw ZipDirectoryError("not a zip archive (no central directory)") }
        if eocd >= 20, bytes[eocd - 20] == 0x50, bytes[eocd - 19] == 0x4b, bytes[eocd - 18] == 0x06, bytes[eocd - 17] == 0x07 {
            throw ZipDirectoryError("zip64 archives are refused")
        }
        // I-2: the inventory must be self-consistent, exactly as a standard archive is laid out, so no reader can see an entry
        // it does not: one disk; entries on this disk == total; no data after the EOCD but its comment; the central directory
        // ends exactly at the EOCD; the walk of exactly `count` headers consumes exactly `cdSize` bytes; every local header
        // matches its central entry; the local entries tile the archive from byte 0 up to the central directory.
        func refuse(_ why: String) -> ZipDirectoryError { ZipDirectoryError("the zip's directory is not self-consistent (\(why)); refused") }
        let disk = u16(eocd + 4), cdDisk = u16(eocd + 6), onDisk = u16(eocd + 8)
        let count = u16(eocd + 10), cdSize = u32(eocd + 12), cdOffset = u32(eocd + 16), commentLength = u16(eocd + 20)
        guard count != 0xFFFF, cdSize != 0xFFFFFFFF, cdOffset != 0xFFFFFFFF else { throw ZipDirectoryError("zip64 archives are refused") }
        guard disk == 0, cdDisk == 0, onDisk == count else { throw refuse("multi-disk fields") }
        guard eocd + 22 + commentLength == bytes.count else { throw refuse("data after the end record") }
        guard cdOffset + cdSize == eocd else { throw refuse("the central directory does not end at the end record") }
        struct Local { var offset: Int; var end: Int }
        var locals: [Local] = []
        var out: [Entry] = []
        var p = cdOffset
        for _ in 0..<count {
            guard p + 46 <= eocd, bytes[p] == 0x50, bytes[p + 1] == 0x4b, bytes[p + 2] == 0x01, bytes[p + 3] == 0x02 else {
                throw refuse("a central header is missing")
            }
            let flags = u16(p + 8), method = u16(p + 10), crc = u32(p + 16)
            let compressed = u32(p + 20), uncompressed = u32(p + 24)
            let nameLength = u16(p + 28), extraLength = u16(p + 30), entryComment = u16(p + 32)
            let entryDisk = u16(p + 34), external = u32(p + 38), localOffset = u32(p + 42)
            guard compressed != 0xFFFFFFFF, uncompressed != 0xFFFFFFFF, localOffset != 0xFFFFFFFF else { throw ZipDirectoryError("zip64 archives are refused") }
            guard entryDisk == 0 else { throw refuse("an entry on another disk") }
            let nameStart = p + 46
            guard nameStart + nameLength + extraLength + entryComment <= eocd else { throw refuse("a central header runs past the directory") }
            let nameBytes = Array(bytes[nameStart..<nameStart + nameLength])
            // The local header: same name, method, sizes and CRC (sizes and CRC may be deferred to a data descriptor, bit 3).
            let l = localOffset
            guard l + 30 <= cdOffset, bytes[l] == 0x50, bytes[l + 1] == 0x4b, bytes[l + 2] == 0x03, bytes[l + 3] == 0x04 else {
                throw refuse("an entry's local header is missing")
            }
            let localFlags = u16(l + 6), localNameLength = u16(l + 26), localExtra = u16(l + 28)
            guard l + 30 + localNameLength + localExtra <= cdOffset, Array(bytes[(l + 30)..<(l + 30 + localNameLength)]) == nameBytes,
                  u16(l + 8) == method, (localFlags & 0x08) == (flags & 0x08) else { throw refuse("a local header differs from its central entry") }
            if flags & 0x08 == 0 {
                guard u32(l + 14) == crc, u32(l + 18) == compressed, u32(l + 22) == uncompressed else { throw refuse("a local header's sizes differ") }
            }
            var dataEnd = l + 30 + localNameLength + localExtra + compressed
            if flags & 0x08 != 0 {
                let signed = dataEnd + 4 <= cdOffset && bytes[dataEnd] == 0x50 && bytes[dataEnd + 1] == 0x4b && bytes[dataEnd + 2] == 0x07 && bytes[dataEnd + 3] == 0x08
                dataEnd += signed ? 16 : 12
            }
            guard dataEnd <= cdOffset else { throw refuse("an entry's data runs into the central directory") }
            locals.append(Local(offset: l, end: dataEnd))
            let name = String(decoding: nameBytes, as: UTF8.self)
            // N-2: Info-ZIP honours Unix mode bits in the high 16 bits for several made-by hosts (Unix, VMS, Atari, BeOS,
            // AtheOS, …), so they are read whatever the host: a symlink is flagged, and any type that is neither a regular file
            // nor a directory refuses the archive.
            let unixMode = (external >> 16) & 0xFFFF
            let type = unixMode & 0o170000
            let isSymlink = type == 0o120000
            guard type == 0 || type == 0o100000 || type == 0o040000 || isSymlink else {
                throw ZipDirectoryError("the zip holds an entry of an unsupported file type (\(ZipDirectoryError.flat(name)))")
            }
            let isDirectory = PathBytes.hasTrailingSlash(name) || type == 0o040000 || (external & 0x10) != 0
            out.append(Entry(name: name, compressedSize: compressed, uncompressedSize: uncompressed, isSymlink: isSymlink, isDirectory: isDirectory,
                             method: method, flags: flags, localFlags: localFlags, crc: UInt32(truncatingIfNeeded: crc)))
            p = nameStart + nameLength + extraLength + entryComment
        }
        guard p == cdOffset + cdSize else { throw refuse("the central directory holds more or fewer headers than the end record counts") }
        var at = 0
        for local in locals.sorted(by: { $0.offset < $1.offset }) {
            guard local.offset == at else { throw refuse(local.offset < at ? "entries overlap" : "bytes between entries") }
            at = local.end
        }
        guard at == cdOffset else { throw refuse("bytes between the last entry and the central directory") }
        return out
    }
}
