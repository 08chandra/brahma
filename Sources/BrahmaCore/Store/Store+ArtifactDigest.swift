import CryptoKit
import Foundation
import BrahmaSafety
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Plan S Task S11: the digest of an artifact's staged copy (the engine's own copy in its staging folder, read by descriptor
/// without following anything), the content half of the per-turn publish dedupe key. Names in byte order, each entry's kind,
/// name and (for a file) size and bytes; nil when a part cannot be read (the publish is then never deduped).
enum StagedArtifactDigest {
    static func of(directory fd: Int32, depth: Int = 0) -> String? {
        var hasher = CryptoKit.SHA256()
        guard feed(&hasher, fd: fd, depth: depth) else { return nil }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func feed(_ hasher: inout CryptoKit.SHA256, fd: Int32, depth: Int) -> Bool {
        guard depth <= Store.artifactWalkDepth,
              let names = DirectoryListing.names(fd: fd, limit: Store.artifactWalkEntries) else { return false }
        for name in names.sorted(by: { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }) {
            var st = stat()
            guard fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { return false }
            hasher.update(data: Data("\(name.utf8.count):".utf8) + Data(name.utf8))
            switch st.st_mode & S_IFMT {
            case S_IFDIR:
                let child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard child >= 0 else { return false }
                defer { close(child) }
                hasher.update(data: Data("d".utf8))
                guard feed(&hasher, fd: child, depth: depth + 1) else { return false }
                hasher.update(data: Data("e".utf8))
            case S_IFREG:
                let file = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                guard file >= 0 else { return false }
                defer { close(file) }
                hasher.update(data: Data("f\(st.st_size):".utf8))
                var buffer = [UInt8](repeating: 0, count: 1 << 16)
                var total: Int64 = 0
                while true {
                    let n = buffer.withUnsafeMutableBytes { read(file, $0.baseAddress, $0.count) }
                    if n == 0 { break }
                    guard n > 0 else { return false }
                    total += Int64(n)
                    hasher.update(data: Data(buffer[0..<n]))
                }
                guard total == Int64(st.st_size) else { return false }
            default:
                return false
            }
        }
        return true
    }
}
