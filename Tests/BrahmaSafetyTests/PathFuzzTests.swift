import Testing
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import BrahmaSafety

/// Plan S Task S15 (spec §10.1): the path layer under races, huge and sparse files, hostile names, depth and fan-out. Every
/// result is the original bytes or a typed refusal; a hang fails the watchdog. Cases and seed come from `FuzzConfig`
/// (500, or 10 000 with `BRAHMA_FUZZ=1`); every failed expectation names the seed and the case.
///
/// S15 split (ruling S15-R1): the `Store.recheckStaged` leg of the swap test joins when S11 (`stageCopy`) lands.
@Suite(.scratch, .serialized) struct PathFuzzTests {
    static let original = Data("ORIGINAL-BYTES".utf8)
    static let homeSecret = Data("SECRET-FROM-HOME".utf8)
    static let siblingSecret = Data("SIBLING-TREE".utf8)

    /// A workspace `<ws>/.brahma/artifacts/a/b/file.txt` holding `original`, a `home` stand-in and a sibling tree that hold
    /// a `b/file.txt` (and a `file.txt`) with other bytes, and the hard-link target.
    struct Fixture {
        let ws: URL
        let dirA: URL, dirB: URL, file: URL
        let home: URL, sibling: URL

        init() throws {
            let base = URL(fileURLWithPath: SandboxPath.resolve(try tempDir().path))
            ws = base.appending(path: "ws")
            dirA = ws.appending(path: ".brahma/artifacts/a")
            dirB = dirA.appending(path: "b")
            file = dirB.appending(path: "file.txt")
            home = base.appending(path: "home")
            sibling = base.appending(path: "sibling")
            let fm = FileManager.default
            for d in [dirB, home.appending(path: "b"), sibling.appending(path: "b")] {
                try fm.createDirectory(at: d, withIntermediateDirectories: true)
            }
            try PathFuzzTests.original.write(to: file)
            for (root, bytes) in [(home, PathFuzzTests.homeSecret), (sibling, PathFuzzTests.siblingSecret)] {
                try bytes.write(to: root.appending(path: "b/file.txt"))
                try bytes.write(to: root.appending(path: "file.txt"))
            }
        }
    }

    /// The shapes a component cycles through: the real thing, links to the home stand-in, `/` and the sibling tree, a FIFO,
    /// a hard link (files only) and nothing.
    enum Shape: CaseIterable { case real, linkHome, linkRoot, linkSibling, fifo, hardLink, deleted }

    /// Removes `name` from `dfd` without following a link (a directory is emptied through its own descriptor).
    static func removeAt(_ dfd: Int32, _ name: String) {
        var st = stat()
        guard fstatat(dfd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { return }
        if st.st_mode & S_IFMT == S_IFDIR {
            let fd = openat(dfd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if fd >= 0 {
                for child in DirectoryListing.names(fd: fd) ?? [] { removeAt(fd, child) }
                close(fd)
            }
            unlinkat(dfd, name, AT_REMOVEDIR)
        } else {
            unlinkat(dfd, name, 0)
        }
    }

    /// The real `a/b/file.txt` from `level` down (0: `a`, 1: `b`, 2: the file), made fresh in `dfd`, descriptor-relative.
    static func makeReal(_ dfd: Int32, level: Int) {
        if level == 2 {
            // Written under a temporary name and renamed in, so a reader never sees it half-written.
            let temp = ".file.txt.\(UUID().uuidString)"
            let fd = openat(dfd, temp, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { return }
            original.withUnsafeBytes { _ = write(fd, $0.baseAddress, $0.count) }
            close(fd)
            if renameat(dfd, temp, dfd, "file.txt") != 0 { unlinkat(dfd, temp, 0) }
            return
        }
        let name = level == 0 ? "a" : "b"
        mkdirat(dfd, name, 0o700)
        let fd = openat(dfd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return }
        makeReal(fd, level: level + 1)
        close(fd)
    }

    /// Puts `shape` at component `level` (0: `a`, 1: `b`, 2: `file.txt`) of the tree under the artifacts directory `top`.
    /// Every step is relative to a descriptor opened without following a link, so the racer never acts through a link it
    /// planted (and never moves the home stand-in's bytes into the workspace).
    static func put(_ shape: Shape, level: Int, top: Int32, home: URL, sibling: URL) {
        var dfd = top
        var opened: [Int32] = []
        defer { opened.forEach { close($0) } }
        for name in ["a", "b"].prefix(level) {
            let next = openat(dfd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { return }
            opened.append(next)
            dfd = next
        }
        let name = ["a", "b", "file.txt"][level]
        let isDirectory = level < 2
        removeAt(dfd, name)
        let target = { (root: URL) in isDirectory ? root.path : root.appending(path: "file.txt").path }
        switch shape {
        case .real: makeReal(dfd, level: level)
        case .linkHome: symlinkat(target(home), dfd, name)
        case .linkRoot: symlinkat("/", dfd, name)
        case .linkSibling: symlinkat(target(sibling), dfd, name)
        case .fifo: mkfifoat(dfd, name, 0o600)
        case .hardLink: if !isDirectory { linkat(AT_FDCWD, home.appending(path: "file.txt").path, dfd, name, 0) }
        case .deleted: break
        }
    }

    /// The readers under test, each giving the bytes it returned (nil: a typed refusal or "missing").
    static func readers(_ f: Fixture) -> [(String, () -> Data?)] {
        [
            ("SafeFS.open", {
                guard let fs = try? SafeFS(workspace: f.ws, ownHandle: nil),
                      let file = try? fs.open(workspacePath: ".brahma/artifacts/a/b/file.txt", maxBytes: 1 << 20) else { return nil }
                var out = Data()
                guard (try? file.forEachChunk { out.append(contentsOf: $0) }) != nil else { return nil }
                return out
            }),
            ("SafeRead.smallText", {
                guard let place = try? Place.verify(f.ws.appending(path: ".brahma/artifacts"), kind: .directory, under: f.ws),
                      let text = try? SafeRead.smallText("a/b/file.txt", under: place) else { return nil }
                return Data(text.utf8)
            }),
            ("EngineFiles.read", {
                (try? EngineFiles.read(workspace: f.ws, dir: ".brahma/artifacts/a/b", name: "file.txt")) ?? nil
            }),
        ]
    }

    /// A racer cycles `a`, `b` and `file.txt` through every shape while each reader runs `FuzzConfig.cases` times: every
    /// result is the original bytes or nothing; a reader that does not return within 5 s fails.
    @Test func concurrentSwapsYieldOriginalOrRefusal() throws {
        let f = try Fixture()
        let top = open(f.ws.appending(path: ".brahma/artifacts").path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        try #require(top >= 0)
        defer { close(top) }
        let stop = Flag()
        let racer = Thread {
            var g = FuzzConfig.generator()
            while !stop.isSet {
                // The whole tree real and fresh again, then one component swapped.
                PathFuzzTests.put(.real, level: 0, top: top, home: f.home, sibling: f.sibling)
                PathFuzzTests.put(Shape.allCases.randomElement(using: &g)!, level: Int.random(in: 0..<3, using: &g), top: top,
                                  home: f.home, sibling: f.sibling)
            }
        }
        racer.start()
        defer { stop.set(); while !racer.isFinished { usleep(1000) } }
        var originals = 0
        for (name, read) in Self.readers(f) {
            for n in 0..<FuzzConfig.cases {
                let result = Watchdog.run(seconds: 5, read)
                switch result {
                case .hung:
                    Issue.record("\(name) hung (seed \(FuzzConfig.seed), case \(n))")
                    return
                case .done(let data?):
                    if data == Self.original { originals += 1 } else {
                        Issue.record("\(name) returned other bytes \(String(decoding: data.prefix(40), as: UTF8.self)) (seed \(FuzzConfig.seed), case \(n))")
                    }
                case .done(nil): break
                }
            }
        }
        // The race is real only if both outcomes were seen; the originals at least once.
        #expect(originals > 0, "no reader ever saw the original (seed \(FuzzConfig.seed))")
    }

    /// A 1 TB sparse file and a 2 GB one (8 MiB written, the rest a hole: a dense 2 GB write is avoided on the shared test
    /// machine; the readers only ever see the size and the first bytes) are refused at the cap: a file of exactly the cap
    /// passes, one byte more is refused, by `SafeFS` and `SafeRead`; `EngineFiles.read` returns at most its limit. Peak RSS
    /// grows by less than 2 × cap + 32 MB.
    @Test func sparseAndHugeFilesStopAtCap() throws {
        let f = try Fixture()
        let dir = f.ws.appending(path: ".brahma/artifacts")
        func sized(_ name: String, _ size: Int64, dense: Int = 0) throws {
            let url = dir.appending(path: name)
            FileManager.default.createFile(atPath: url.path, contents: Data(repeating: 0x41, count: dense))
            let fd = open(url.path, O_WRONLY)
            defer { close(fd) }
            #expect(ftruncate(fd, off_t(size)) == 0)
        }
        let cap = 1 << 20, small = SafeRead.defaultLimit
        try sized("tera", 1 << 40)
        try sized("giga", 2 << 30, dense: 8 << 20)
        try sized("atCap", Int64(cap), dense: cap)
        try sized("overCap", Int64(cap + 1), dense: cap + 1)
        try sized("smallAt", Int64(small), dense: small)
        try sized("smallOver", Int64(small + 1), dense: small + 1)
        let before = Self.peakRSS()
        let started = Date()
        let fs = try SafeFS(workspace: f.ws, ownHandle: nil)
        for name in ["tera", "giga", "overCap"] {
            #expect(throws: SafeFSError.self) { _ = try fs.open(workspacePath: ".brahma/artifacts/\(name)", maxBytes: cap) }
        }
        #expect(try fs.open(workspacePath: ".brahma/artifacts/atCap", maxBytes: cap).size == cap)
        let place = try Place.verify(dir, kind: .directory, under: f.ws)
        for name in ["tera", "giga", "smallOver"] {
            #expect(throws: SafeReadError.tooLarge(small)) { _ = try SafeRead.smallText(name, under: place) }
        }
        #expect(try SafeRead.smallText("smallAt", under: place).utf8.count == small)
        for name in ["tera", "giga"] {
            let data = try EngineFiles.read(workspace: f.ws, dir: ".brahma/artifacts", name: name, limit: cap)
            #expect(data?.count == cap)
        }
        #expect(Date().timeIntervalSince(started) < 10)
        let grown = Self.peakRSS() - before
        #expect(grown < Int64(2 * cap + (32 << 20)), "peak RSS grew by \(grown) bytes")
    }

    /// Names drawn from Cc, Cf, Zl, Zp, the bidi and ZWJ controls, NUL, `/`, `..`, 256-byte names and NFC/NFD pairs: each
    /// is refused as `.badPath`, or it round-trips (a file created under that name opens through `SafeFS` with its bytes).
    /// The controls, the listed bidi/zero-width characters, `/`, `..` and over-long names are always refused.
    @Test func unicodeNamesRoundTripOrBadPath() throws {
        let f = try Fixture()
        let fs = try SafeFS(workspace: f.ws, ownHandle: nil)
        // Their own directory: the fixture's `a` must not take a generated name.
        let dir = f.ws.appending(path: ".brahma/artifacts/names")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let hostile: [Unicode.Scalar] = [
            "\u{0}", "\u{1}", "\u{1B}", "\u{7F}", "\u{85}", "\u{9F}", "\u{AD}", "\u{61C}", "\u{180E}", "\u{200B}", "\u{200C}",
            "\u{200D}", "\u{200E}", "\u{200F}", "\u{2028}", "\u{2029}", "\u{202A}", "\u{202E}", "\u{2060}", "\u{2061}",
            "\u{2064}", "\u{2066}", "\u{2069}", "\u{206A}", "\u{206F}", "\u{FEFF}", "\u{FFF9}", "\u{FFFB}", "\u{110BD}",
            "\u{1D173}", "\u{E0001}", "\u{E0041}", "\u{E007F}",
        ]
        let plain: [Unicode.Scalar] = ["a", "Z", "0", "-", "_", ".", " ", "é", "ß", "Ω", "中", "😀", "\u{301}", "\u{FE0F}"]
        var g = FuzzConfig.generator()
        var roundTrips = 0
        for n in 0..<FuzzConfig.cases {
            var scalars = (0..<Int.random(in: 1...12, using: &g)).map { _ in plain.randomElement(using: &g)! }
            let kind = Int.random(in: 0..<6, using: &g)
            switch kind {
            case 0: scalars.insert(hostile.randomElement(using: &g)!, at: Int.random(in: 0...scalars.count, using: &g))
            case 1: scalars = Array("..".unicodeScalars)
            case 2: scalars.insert("/", at: Int.random(in: 0...scalars.count, using: &g))
            case 3: scalars = Array(repeating: "x", count: 256)
            default: break
            }
            var name = String(String.UnicodeScalarView(scalars))
            if kind == 4 { name = name.decomposedStringWithCanonicalMapping } else if kind == 5 { name = name.precomposedStringWithCanonicalMapping }
            let where_ = "name \(name.unicodeScalars.map { String($0.value, radix: 16) }) (seed \(FuzzConfig.seed), case \(n))"
            let accepted: Bool
            do { try SafeFS.checkComponent(name); accepted = true } catch { accepted = false }
            // NUL, a control, a listed bidi or zero-width character, `..`, `/` and a 256-byte name are refused; another
            // format character or a line/paragraph separator is refused or round-trips.
            let listed: Set<UInt32> = [0x0, 0x1, 0x1B, 0x7F, 0x85, 0x9F, 0xAD, 0x61C, 0x180E, 0x200B, 0x200C, 0x200D, 0x200E,
                                       0x200F, 0x202A, 0x202E, 0x2060, 0x2066, 0x2069, 0xFEFF]
            let mustRefuse = (kind == 0 && name.unicodeScalars.contains { listed.contains($0.value) }) || (1...3).contains(kind)
            if mustRefuse {
                #expect(!accepted, "\(where_) was accepted")
                // A `/` makes more components, each checked on its own; every other hostile name is refused outright.
                if kind != 2 {
                    #expect(throws: SafeFSError.badPath, "\(where_)") { _ = try fs.open(workspacePath: ".brahma/artifacts/names/\(name)", maxBytes: 64) }
                }
                continue
            }
            guard accepted else { continue }
            // Created under the name as given (NFC or NFD), opened back under the other form when there is one.
            let bytes = Data("case \(n)".utf8)
            let url = dir.appending(path: name)
            guard FileManager.default.createFile(atPath: url.path, contents: bytes) else {
                Issue.record("\(where_): the fixture could not create it"); continue
            }
            defer { unlink(url.path) }
            let other = kind == 4 ? name.precomposedStringWithCanonicalMapping : name.decomposedStringWithCanonicalMapping
            for asked in Set([name, other]) where SafeFS.isComponent(asked) {
                do {
                    let file = try fs.open(workspacePath: ".brahma/artifacts/names/\(asked)", maxBytes: 64)
                    var out = Data()
                    try file.forEachChunk { out.append(contentsOf: $0) }
                    #expect(out == bytes, "\(where_)")
                    roundTrips += 1
                } catch {
                    // A normalization variant on a file system that keeps both forms apart is not there: that is a refusal.
                    #expect(asked != name, "\(where_): \(error)")
                }
            }
        }
        #expect(roundTrips > 0)
    }

    /// A 300-deep path and a 100 000-wide directory are capped with a typed error within 10 s: `SafeFS` refuses a path of
    /// more than `SafeFS.maxComponents` parts as `.badPath`; `DirectoryListing.names` stops at its limit.
    @Test func depthAndFanOutAreCapped() throws {
        let f = try Fixture()
        let fs = try SafeFS(workspace: f.ws, ownHandle: nil)
        let deep = ([".brahma", "artifacts"] + Array(repeating: "d", count: 300) + ["f"]).joined(separator: "/")
        var started = Date()
        #expect(throws: SafeFSError.badPath) { _ = try fs.open(workspacePath: deep, maxBytes: 64) }
        #expect(Date().timeIntervalSince(started) < 10)
        let wide = f.ws.appending(path: ".brahma/artifacts/wide")
        try FileManager.default.createDirectory(at: wide, withIntermediateDirectories: true)
        let wfd = open(wide.path, O_RDONLY | O_DIRECTORY)
        defer { close(wfd) }
        for i in 0..<100_000 {
            let fd = openat(wfd, "f\(i)", O_CREAT | O_WRONLY | O_CLOEXEC, 0o600)
            if fd >= 0 { close(fd) }
        }
        // The clock covers the capped call, not the fixture's 100 000 creates.
        started = Date()
        let names = try #require(DirectoryListing.names(fd: wfd, limit: 1000))
        #expect(names.count == 1000)
        #expect(Date().timeIntervalSince(started) < 10, "took \(Date().timeIntervalSince(started)) s")
    }

    /// `SafeFS.map` reads the typed kind, never the message: an arbitrary message maps by its kind alone.
    @Test func mapUsesKindNotText() {
        var g = FuzzConfig.generator()
        let messages = ["is a symbolic link", "has another hard link", "is not a regular file", "is not a directory", "",
                        "is owned by another user (uid 0)", "kept changing"]
        for n in 0..<FuzzConfig.cases {
            let text = messages.randomElement(using: &g)! + String(Int.random(in: 0..<1000, using: &g))
            let kind = UnsafeEngineFile.UnsafeKind.allCases.randomElement(using: &g)!
            let mapped = SafeFS.map(UnsafeEngineFile(path: "/p", problem: text, kind: kind))
            let expected: SafeFSError
            switch kind {
            case .link, .multiplyLinked: expected = .linked
            case .notRegular: expected = .notRegular
            case .notOwned: expected = .notAllowed
            case .tooLarge, .changedDuringOpen, .io: expected = .io("/p \(text)")
            }
            #expect(mapped == expected, "\(kind) \(text) (seed \(FuzzConfig.seed), case \(n))")
        }
    }

    // MARK: Support

    static func peakRSS() -> Int64 {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        #if canImport(Darwin)
        return Int64(usage.ru_maxrss)
        #else
        return Int64(usage.ru_maxrss) * 1024
        #endif
    }
}

/// A stop flag shared with the racer thread.
final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

/// Runs a body on its own thread and waits at most `seconds` for it.
enum Watchdog {
    enum Outcome<T> { case done(T), hung }

    static func run<T>(seconds: Double, _ body: @escaping () -> T) -> Outcome<T> {
        let box = Box<T>()
        let done = DispatchSemaphore(value: 0)
        Thread { box.value = body(); done.signal() }.start()
        guard done.wait(timeout: .now() + seconds) == .success else { return .hung }
        return .done(box.value!)
    }

    private final class Box<T>: @unchecked Sendable { var value: T? }
}
