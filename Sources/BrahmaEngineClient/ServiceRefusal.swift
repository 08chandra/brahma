import Foundation
import BrahmaFoundation
import BrahmaSafety
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Final review F4: why the engine service refused to start, for whoever started it. A refusal before the socket is up ends
/// the process with exit 0 (ruling 7: no respawn) and its reason on stderr, which the app never sees; it then showed
/// "Starting" for ever. The service also writes the reason to `<run>/service.refusal` (0600 in the 0700 run directory),
/// when that directory is there and its own (nothing is ever created for it), and removes the file when it next starts.
public enum ServiceRefusal {
    public static let name = "service.refusal"
    public static let maxBytes = 2048

    /// Best effort (false: not recorded). Never creates the run directory.
    @discardableResult
    public static func record(_ reason: String, paths: BrahmaPaths) -> Bool {
        do {
            let run = try EngineFiles.openAnchored(paths.runDir)
            try EngineFiles.replaceFile(in: run, relative: name, data: Data(clean(reason).utf8), mode: 0o600)
            return true
        } catch {
            return false
        }
    }

    /// A recorded reason and when it was written (the file's own time).
    public struct Record: Equatable, Sendable {
        public var text: String
        public var at: Date
        public init(text: String, at: Date) {
            self.text = text
            self.at = at
        }
    }

    public static func read(_ paths: BrahmaPaths) -> String? { latest(paths)?.text }

    /// The recorded reason: honoured only from a plain file of this user, mode 0600, with one name, at most `maxBytes`.
    public static func latest(_ paths: BrahmaPaths) -> Record? {
        let opened: (fd: Int32, st: stat)
        do { opened = try EngineFiles.openAnchored(paths.runDir).openEntry(name) } catch { return nil }
        defer { close(opened.fd) }
        let st = opened.st
        guard st.st_mode & S_IFMT == S_IFREG, st.st_uid == getuid(), st.st_mode & 0o7777 == 0o600, st.st_nlink == 1,
              st.st_size > 0, st.st_size <= maxBytes else { return nil }
        var bytes = [UInt8](repeating: 0, count: Int(st.st_size))
        var got = 0
        while got < bytes.count {
            let n = bytes.withUnsafeMutableBytes { Foundation.read(opened.fd, $0.baseAddress! + got, $0.count - got) }
            if n < 0 { if errno == EINTR || errno == EAGAIN { continue }; return nil }
            if n == 0 { break }
            got += n
        }
        let text = clean(String(decoding: bytes[0..<got], as: UTF8.self))
        let at = Date(timeIntervalSince1970: Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9)
        return text.isEmpty ? nil : Record(text: text, at: at)
    }

    /// Removes the record (none there: nothing to do).
    public static func clear(_ paths: BrahmaPaths) throws {
        let run = try EngineFiles.openAnchored(paths.runDir)
        guard run.status(of: name) != nil else { return }
        try run.remove(name)
    }

    /// One line of printable text, cut to fit.
    static func clean(_ text: String) -> String {
        let flat = String(String.UnicodeScalarView(text.unicodeScalars.map { $0.value < 0x20 || $0.value == 0x7F ? " " : $0 }))
        var out = flat.trimmingCharacters(in: .whitespaces)
        while out.utf8.count > maxBytes { out.removeLast() }
        return out
    }
}
