import CryptoKit
import Foundation
import BrahmaSafety

/// What the engine may take out of the root checkout after it saved it (`quarantineRoot`, `restoreMain`). The root is the
/// owner's: `git clean` never runs there, since what it calls untracked depends on the `.gitignore` of the moment. A reset puts
/// `main`'s `.gitignore` back, and a file that only the uncommitted one named was never saved.
extension GitWorkspace {
    /// The root checkout holds files the engine cannot save (`stage` refused them: unreadable, another hard link, a link leading
    /// outside, …). It is not reset while they are there.
    struct RootFilesRefused: Error, Equatable {
        var files: [UnsafeEngineFile]
    }

    /// Each refused file with its reason, by its path in the checkout, at most `max` of them, on one line.
    func refusedNames(_ files: [UnsafeEngineFile], max: Int) -> String {
        let names = files.prefix(max).map { file in
            let name = PathBytes.dropping(file.path, dir: root.path) ?? file.path
            let reason = PathBytes.dropping(file.problem, suffix: "; left out of the commit") ?? file.problem
            return "\(Store.flat(name, max: 200)) (\(Store.flat(reason, max: 120)))"
        }
        return names.joined(separator: "; ") + (files.count > max ? "; and \(files.count - max) more" : "")
    }

    /// Refuses `command`, which would reset the root checkout or judge it clean, while files in it cannot be saved.
    func requireSavable(_ refused: [UnsafeEngineFile], command: String) throws {
        guard !refused.isEmpty else { return }
        throw GitError.failed(command: command, status: -1,
                              stderr: "the main checkout holds files Brahma cannot save: \(refusedNames(refused, max: 3))")
    }

    /// The untracked files in the root checkout that its ignore rules do not name, for a message: empty when git cannot say.
    func visibleFiles() -> [String] {
        var names: [String] = []
        bestEffort("listing the files that stay in the root checkout") {
            let out = try main.run(["ls-files", "-z", "--others", "--exclude-standard"], maxOutput: planBarrierOutputLimit)
            names = out.stdout.split(separator: 0, omittingEmptySubsequences: true).compactMap { entry in
                guard let first = entry.split(separator: UInt8(ascii: "/")).first, !Self.isEngineName(Array(first)) else { return nil }
                return Self.shown(Data(entry))
            }
        }
        return names
    }

    /// A file as a tree of the engine's records it: the mode (`100644`, `100755`, `120000`) and the blob of its exact bytes.
    struct SavedFile: Equatable, Sendable {
        var bytes: [UInt8]
        var mode: String
        var id: String
    }

    /// Every file of `tree` (a tree or a commit). Throws unless the whole listing was read.
    private func treeFiles(_ tree: String) throws -> [SavedFile] {
        let out = try main.run(["ls-tree", "-r", "-z", "--full-tree", tree], maxOutput: planBarrierOutputLimit)
        if out.timedOut || out.cut {
            throw GitError.failed(command: "ls-tree", status: -1, stderr: "cannot list the saved files (\(out.timedOut ? "timed out" : "listing too long"))")
        }
        return try out.stdout.split(separator: 0, omittingEmptySubsequences: true).map { entry in
            let fields = String(decoding: entry.prefix { $0 != UInt8(ascii: "\t") }, as: UTF8.self).split(separator: " ")
            guard let tab = entry.firstIndex(of: UInt8(ascii: "\t")), fields.count == 3 else {
                throw GitError.failed(command: "ls-tree", status: -1, stderr: "an unexpected line in the listing of the saved files")
            }
            return SavedFile(bytes: Array(entry[entry.index(after: tab)...]), mode: String(fields[0]), id: String(fields[2]))
        }
    }

    /// The files the tree `saved` holds and `target` does not: all that may leave the root when it goes back to `target`. Read
    /// before anything moves. A name that folds to one of `target`'s (another case or form: on this volume the same file) is
    /// left out, as are the engine's own directories and nested repositories.
    func savedFiles(in saved: String, notIn target: String) throws -> [SavedFile] {
        let taken = Set(try treeFiles(target).map { Self.foldedName($0.bytes) })
        return try treeFiles(saved).filter { file in
            guard file.mode != "160000", let first = file.bytes.split(separator: UInt8(ascii: "/")).first else { return false }
            return !Self.isEngineName(Array(first)) && !taken.contains(Self.foldedName(file.bytes))
        }
    }

    /// Sets the index and the tracked files of the root checkout to `commit`, then takes out `leaving` (`savedFiles`). The caller
    /// holds main's lock and has checked the root (`requireCompanyRoot`) and saved what it held. The index goes first, by
    /// itself: `reset --hard` deletes what the old index tracked and `commit` does not, unseen, and a file the owner added by
    /// force though it is ignored was never saved. So only `removeSaved` takes a file out, and it looks at each.
    func resetRoot(to commit: String, leaving: [SavedFile]) throws {
        try main.run(["read-tree", "--reset", commit])
        try main.run(["reset", "--hard", "--quiet", "--no-recurse-submodules", commit])
        removeSaved(leaving)
    }

    /// Removes each of `files` from the root checkout if it is still exactly what was saved; anything else stays (the next look
    /// at the root finds it and saves it). Never throws: the saved commit and its ask stand whatever is left here. Each file is
    /// read through descriptors (`EngineFiles.staged`) and unlinked relative to the directory it was found in, which is reached
    /// without following a link; a directory is never removed, so empty ones may stay.
    private func removeSaved(_ files: [SavedFile]) {
        guard !files.isEmpty else { return }
        testHook?("saved")
        var places: [String: [String: SavedFile]] = [:]
        for file in files {
            let cut = file.bytes.lastIndex(of: UInt8(ascii: "/"))
            let parent = cut.map { Array(file.bytes[..<$0]) } ?? []
            let name = cut.map { Array(file.bytes[($0 + 1)...]) } ?? file.bytes
            // A name that is not UTF-8 cannot be on an APFS volume; were one found elsewhere, it stays.
            guard let place = String(bytes: parent, encoding: .utf8), let entry = String(bytes: name, encoding: .utf8) else { continue }
            places[place, default: [:]][entry] = file
        }
        bestEffort("opening the root checkout to remove the saved files") {
            let top = try EngineFiles.openWalked(workspace: root, "")
            for (place, entries) in places {
                bestEffort("removing saved files from the root checkout") {
                    _ = try EngineFiles.removeFilesNoFollow(under: root, place, maxDepth: 1, maxEntries: .max, enter: { _ in false },
                                                            shouldRemove: { name, st in
                        guard let file = entries[name] else { return false }
                        return file.id.count == 64 ? Self.isStill(file, in: top, found: st, hashing: SHA256())
                            : Self.isStill(file, in: top, found: st, hashing: Insecure.SHA1())
                    })
                }
            }
        }
    }

    /// Whether `file` is, in the open root `top`, still the bytes and mode that were saved, and the entry `found` there. The hash
    /// is git's own object id (SHA-1 in most repositories): it is compared with the id git gave the saved blob.
    private static func isStill(_ file: SavedFile, in top: EngineFiles.OpenDirectory, found: stat, hashing start: some HashFunction) -> Bool {
        var hash = start
        let parts = file.bytes.split(separator: UInt8(ascii: "/")).map(Array.init)
        switch EngineFiles.staged(in: top, relative: parts, shown: String(decoding: file.bytes, as: UTF8.self)) {
        case .link(let target):
            guard file.mode == "120000" else { return false }
            hash.update(data: Data("blob \(target.count)\u{0}".utf8))
            hash.update(data: Data(target))
        case .file(let fd, let size, let executable):
            defer { close(fd) }
            var opened = stat()
            guard file.mode == (executable ? "100755" : "100644"), fstat(fd, &opened) == 0,
                  opened.st_dev == found.st_dev, opened.st_ino == found.st_ino else { return false }
            hash.update(data: Data("blob \(size)\u{0}".utf8))
            var buffer = [UInt8](repeating: 0, count: 256 * 1024)
            var left = size
            while left > 0 {
                let got = Foundation.read(fd, &buffer, Int(min(Int64(buffer.count), left)))
                if got < 0, errno == EINTR { continue }
                guard got > 0 else { return false }
                hash.update(data: Data(buffer[0..<got]))
                left -= Int64(got)
            }
        case .missing, .unreachable, .directory, .refused:
            return false
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined() == file.id
    }
}
