import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// The engine's own side of a publish (Plan S Task S11): a fresh staging folder in the company's `.brahma/artifacts`
/// (opened through `EngineFiles`, every step by descriptor, never through a link), filled from the helper's quiescent copy
/// (`HelperReply.copy`), then renamed into place as `<number>-<slug>`, or removed. Nothing here opens an agent's file.
struct ArtifactStaging {
    static let prefix = ".staging-"
    /// A staging folder older than this was left by a publish that never finished (the engine stopped mid-copy).
    static let stale: TimeInterval = 3600

    let artifactsFd: Int32
    let shownDir: String
    let name: String
    let fd: Int32

    /// Opens (making it when missing) `.brahma/artifacts`, removes stale staging folders and makes a fresh one.
    static func make(workspace: URL) throws -> ArtifactStaging {
        let artifactsFd: Int32
        do { artifactsFd = try EngineFiles.openDirectory(workspace: workspace, ".brahma/artifacts") } catch let e as UnsafeEngineFile {
            throw WorkError.invalid("the artifacts folder is unsafe: \(e.problem)")
        }
        let shownDir = workspace.appending(path: ".brahma/artifacts").path
        sweepStale(artifactsFd, shownDir: shownDir, now: Date())
        let name = "\(prefix)\(UUID().uuidString)"
        guard mkdirat(artifactsFd, name, 0o755) == 0 else {
            closeDescriptor(artifactsFd)
            throw WorkError.invalid("the artifact could not be stored")
        }
        let fd = openat(artifactsFd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            try? EngineFiles.removeEntry(dfd: artifactsFd, name: name, shown: shownDir + "/" + name)
            closeDescriptor(artifactsFd)
            throw WorkError.invalid("the artifact could not be stored")
        }
        return ArtifactStaging(artifactsFd: artifactsFd, shownDir: shownDir, name: name, fd: fd)
    }

    /// Renames the staging folder to `folder`; a leftover of an earlier crash under that name is the engine's own and goes.
    func place(as folder: String) throws {
        var existing = stat()
        if fstatat(artifactsFd, folder, &existing, AT_SYMLINK_NOFOLLOW) == 0 {
            try EngineFiles.removeEntry(dfd: artifactsFd, name: folder, shown: shownDir + "/" + folder)
        }
        guard renameat(artifactsFd, name, artifactsFd, folder) == 0 else { throw WorkError.invalid("the artifact could not be stored") }
    }

    /// Removes `entry` (the staging folder, or a placed folder whose transaction failed) by descriptor.
    func remove(_ entry: String) throws {
        try EngineFiles.removeEntry(dfd: artifactsFd, name: entry, shown: shownDir + "/" + entry)
    }

    func closeAll() {
        closeDescriptor(fd)
        closeDescriptor(artifactsFd)
    }

    /// Removes, by descriptor, the staging folders a publish that never finished left behind.
    static func sweepStale(_ artifactsFd: Int32, shownDir: String, now: Date) {
        for name in DirectoryListing.names(fd: artifactsFd, limit: 10_000) ?? [] where PathBytes.hasPrefix(name, prefix) {
            var st = stat()
            guard fstatat(artifactsFd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            #if canImport(Darwin)
            let modified = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
            #else
            let modified = Date(timeIntervalSince1970: TimeInterval(st.st_mtim.tv_sec))
            #endif
            guard now.timeIntervalSince(modified) > stale else { continue }
            try? EngineFiles.removeEntry(dfd: artifactsFd, name: name, shown: shownDir + "/" + name)
        }
    }
}

extension Store {
    /// `realpath(3)` of `path`, or nil.
    static func realPath(_ path: String) -> String? {
        guard let p = realpath(path, nil) else { return nil }
        defer { free(p) }
        return String(cString: p)
    }
}
