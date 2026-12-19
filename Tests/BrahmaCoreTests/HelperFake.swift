import Foundation
@testable import BrahmaSafety

/// S8 fix round 1 (Ruling S8-R1): a misbehaving stand-in for `brahma-helper`, compiled from C once per test process. The
/// helper's profile is deny-default (`SeatbeltProfile.renderConfined`): it runs only `<helper dir>/brahma-helper`, maps code
/// only from the system and that binary, and never forks, so a `#!/bin/sh` fake (which needs `/bin/sh`, `cat`, `printf`)
/// cannot stand in for it any more. Each fake sits alone in its own directory as `brahma-helper`, beside a `mode` file it
/// reads (its directory is readable under the helper policy) to pick what it does:
///
/// - `sleeps`: never answers; `termignore`: ignores SIGTERM and never answers (the SIGKILL escalation, M8);
/// - `floods`: reads its request, then writes 300 MB to standard output;
/// - `empty`, `garbage`, `v2`, `exit3`, `ok`: reads its request and prints `{}`, `not json`, a protocol 2 response, an ok
///   response with exit status 3, an ok response;
/// - `session`: an ok response, with exit status 3 unless it leads its own session;
/// - `forks`: `fork()`s a `setsid` child that execs `/bin/sleep 1000`, says `straggler=<pid>` (or `fork=denied errno=<n>`)
///   on standard error, then prints an ok response;
/// - `links`: links `out/x` to `/etc/hosts` and lists it.
///
/// `--protocol` prints `1`, so `HelperBinary.verify` takes it.
enum HelperFake {
    static let source = #"""
    #include <errno.h>
    #include <signal.h>
    #include <stdio.h>
    #include <stdlib.h>
    #include <string.h>
    #include <unistd.h>
    static const char *ok = "{\"v\":1,\"result\":{\"ok\":{\"verdicts\":{}}},\"files\":[]}";
    static void drain(void) { char b[4096]; while (read(0, b, sizeof b) > 0) {} }
    int main(int argc, char **argv) {
        if (argc == 2 && !strcmp(argv[1], "--protocol")) { puts("1"); return 0; }
        char path[4096]; strncpy(path, argv[0], sizeof path - 8); path[sizeof path - 8] = 0;
        char *slash = strrchr(path, '/'); if (!slash) return 5;
        strcpy(slash, "/mode");
        FILE *f = fopen(path, "r");
        if (!f) { fprintf(stderr, "no mode file (errno %d)\n", errno); return 5; }
        char mode[64] = {0}; if (!fgets(mode, sizeof mode, f)) return 5; mode[strcspn(mode, "\n")] = 0; fclose(f);
        if (!strcmp(mode, "sleeps")) { for (;;) pause(); }
        if (!strcmp(mode, "termignore")) { signal(SIGTERM, SIG_IGN); for (;;) pause(); }
        drain();
        if (!strcmp(mode, "floods")) {
            static char b[65536]; memset(b, '0', sizeof b);
            for (long sent = 0; sent < 314572800L; sent += sizeof b) if (write(1, b, sizeof b) < 0) return 4;
            return 0;
        }
        if (!strcmp(mode, "empty")) { printf("{}"); return 0; }
        if (!strcmp(mode, "garbage")) { printf("not json"); return 0; }
        if (!strcmp(mode, "v2")) { printf("{\"v\":2,\"result\":{\"ok\":{\"verdicts\":{}}},\"files\":[]}"); return 0; }
        if (!strcmp(mode, "exit3")) { printf("%s", ok); return 3; }
        if (!strcmp(mode, "session")) { printf("%s", ok); return getsid(0) == getpid() ? 0 : 3; }
        if (!strcmp(mode, "ok")) { printf("%s", ok); return 0; }
        if (!strcmp(mode, "forks")) {
            pid_t p = fork();
            if (p == 0) { setsid(); char *a[] = { "/bin/sleep", "1000", NULL }; execv(a[0], a); _exit(7); }
            if (p < 0) fprintf(stderr, "fork=denied errno=%d\n", errno); else fprintf(stderr, "straggler=%d\n", (int)p);
            printf("%s", ok); return 0;
        }
        if (!strcmp(mode, "links")) {
            symlink("/etc/hosts", "out/x");
            printf("{\"v\":1,\"result\":{\"ok\":{\"verdicts\":{}}},\"files\":[{\"name\":\"x\",\"size\":3,\"sha256\":\"%s\"}]}",
                   "0000000000000000000000000000000000000000000000000000000000000000");
            return 0;
        }
        fprintf(stderr, "unknown mode %s\n", mode);
        return 6;
    }
    """#

    private static let lock = NSLock()
    nonisolated(unsafe) private static var built: URL??

    /// The compiled fake (resolved), once per process; nil when there is no C compiler.
    static func binary() -> URL? {
        lock.withLock {
            if let built { return built }
            let result = compile()
            built = .some(result)
            return result
        }
    }

    /// A fresh directory holding the fake as `brahma-helper` and its `mode`, verified as the engine verifies its helper.
    static func install(_ mode: String) throws -> URL {
        guard let binary = binary() else { throw HelperClientTests.HelperTestError("no C compiler for the fake helper") }
        let dir = binary.deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "\(mode)-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let helper = dir.appending(path: HelperBinary.name)
        try FileManager.default.copyItem(at: binary, to: helper)
        try Data("\(mode)\n".utf8).write(to: dir.appending(path: "mode"))
        guard case .allow(let verified, _) = HelperBinary.verify(helper, forbiddenRoots: []) else {
            throw HelperClientTests.HelperTestError("the fake helper (\(mode)) did not verify")
        }
        return verified
    }

    private static func compile() -> URL? {
        do {
            let root = FakeTools.toolsDir.appending(path: "helperfake-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
            let dir = root.appending(path: "build", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let source = dir.appending(path: "fake.c"), binary = dir.appending(path: HelperBinary.name)
            try Data(Self.source.utf8).write(to: source)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/cc")
            p.arguments = ["-O", "-o", binary.path, source.path]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try p.run()
            TestReap.wait(p, limit: TestReap.runLimit)
            guard p.terminationStatus == 0, FileManager.default.isExecutableFile(atPath: binary.path) else { return nil }
            return binary.resolvedForSandbox
        } catch {
            return nil
        }
    }
}
