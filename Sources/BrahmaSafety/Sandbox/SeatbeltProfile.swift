import Foundation

/// The Seatbelt (SBPL) profile of one sandboxed command. Rule order, as the brief pins it (two deliberate deltas below):
///
/// ```
/// (version 1)
/// (allow default)
/// (deny file-read-data (subpath "<userHome>") (subpath "/Volumes") (subpath "<each engine home>"))
/// (allow file-read-data (subpath "<each readable + writable>") <toolchain reads>)
/// (deny file-read* file-read-data (subpath "<each read workspace>/.brahma"))                                   ; final I1
/// (allow file-read-metadata (literal "<each read workspace>/.brahma"))                                         ; final I1
/// (allow file-read* file-read-data (subpath "<.brahma/each readableDotBrahma>") <policy entries in .brahma>)    ; final I1
///     (`hiddenReads`, C5b-8: each is hidden the same way, its policy entries re-allowed, in these three rules)
/// (deny file-read* file-read-data (subpath "<each protected>") (subpath "<each other company workspace>"))
/// (deny file-read* file-read-data (subpath "<each policy read deny>"))                                         ; B19
/// (deny file-write* (require-not (require-any (subpath "<each writable>") <toolchain writes>
///     (literal "/dev/null") (literal "/dev/tty") (literal "/dev/dtracehelper") (regex #"^/dev/fd/"))))
/// (deny file-write* file-link (subpath "<each policy write deny>"))                                           ; canary denyWrite
/// (allow file-write-create (regex #"^<T>/TemporaryDirectory\.[A-Za-z0-9]+(/\.keep-directory)?$"))         ; toolchain only
/// (deny file-write-data file-write-unlink … (regex #"^<T>/TemporaryDirectory\."))                            ; toolchain only
/// (deny file-write-create (require-all (regex #"^<T>/TemporaryDirectory\.") <not a directory or regular file>)) ; toolchain only
/// (deny file-link (require-not (require-any (subpath "<each writable>"))))                              ; fix round 5
/// (deny file-clone (require-not (require-any (subpath "<each writable>") <each readable + toolchain read>)))  ; fix round 6
/// (deny file-clone (require-all (vnode-type DIRECTORY) (require-not (require-any (subpath "<each writable>")))))  ; round 7
/// (deny file-clone (subpath "<each protected>") (subpath "<each other company workspace>"))                      ; round 7
/// (deny file-clone (subpath "<each policy read deny>"))                                                          ; B19
/// (deny file-clone (require-all (require-any <each hidden .brahma>) (require-not (require-any <re-allowed>))))  ; final I1
/// (deny file-clone (require-all (subpath "<each engine home>") (require-not (require-any (subpath "<each writable + readable>")))))
/// (deny file-mount file-unmount file-mount-update)                                                               ; round 7
/// (deny signal (require-not (target same-sandbox)))
/// (deny process-info* (require-not (target same-sandbox)))
/// (allow process-info-listpids)
/// (deny mach-priv-task-port mach-task-name (require-not (target same-sandbox)))
/// (deny system-debug (require-not (target same-sandbox)))
/// (deny system-sched (require-not (target same-sandbox)))
/// (deny system-suspend-resume)
/// (deny sysctl-read (sysctl-name-prefix "kern.proc.") …)                        ; `processSysctls`
/// (deny mach-lookup … the brief's names … (global-name "com.apple.cfprefsd.agent") (global-name "com.apple.cfprefsd.daemon")
///     … (global-name "com.apple.DiskArbitration.diskarbitrationd"))                                               ; round 8
/// (deny process-exec …)
/// (deny job-creation)                                                          ; explicit (copy audit)
/// (allow mach-lookup (global-name "com.apple.windowserver.active") …)          ; toolchain only
/// (deny network*)
/// (allow network-outbound (remote ip "localhost:<proxyPort>"))                  ; .outbound / .loopbackListen
/// (allow network-bind network-inbound (local ip "localhost:<each port>"))       ; .loopbackListen only
/// (allow network-outbound (remote ip "localhost:<each port>"))                  ; .loopbackListen only
/// (allow network-outbound (remote ip "localhost:<port>"))                       ; .loopbackConnect only (S8), no proxy
/// (deny network-outbound (remote unix-socket (subpath "<each engine home>/run")) (subpath "<each engine home>/run"))  ; R-R1
/// (deny file-write* (require-all (subpath "<each engine home>/run") (require-not (require-any (subpath "<each writable>"))))
///     (literal "<each engine home>/run") (literal "<…>/run/engine.sock") (literal "<each engine home and its ancestors>"))  ; R-R1
/// ```
///
/// Deltas from the brief, both stricter, both found by running Seatbelt:
/// - The protected rule names `file-read-data` explicitly. Seatbelt checks a rule for the specific operation before a
///   wildcard one, so `(deny file-read* …)` alone does not override the earlier `(allow file-read-data …)` of a readable
///   entry that contains the protected path: `cat` inside it still worked (`ls` did not).
/// - cfprefsd's two mach services are denied: a preference write is performed by cfprefsd outside the sandbox, so
///   `defaults write` reached the owner's `~/Library/Preferences` (other apps' settings, a persistence and code-execution
///   route). Seatbelt's `user-preference-write` operation did not stop it under `sandbox-exec`.
///
/// Every string is escaped (`quote`, `regexEscape`); the policy's paths are the validated strings (`ValidatedPolicy`) and
/// every baseline path is resolved; paths holding characters no profile string may carry are refused before rendering
/// (`SandboxPolicyCheck`).
public enum SeatbeltProfile {
    /// The `.brahma` children every turn may read when they exist (5L-1). `hooks` and the shell prefix must be readable for
    /// git and Bash to start; `ext` holds mounted extension parts whose scripts run in Bash; `cache/shared` is the read-only
    /// layer checks write. `ext-review` is not one (10b, B-M9): a proposed extension's review page quotes unapproved skill
    /// text, so only the turns of its internal reviewer read it (`reviewPages`), and the owner in the app. `ext-try` (the owner's
    /// `ext try` copies) is readable only by that one throwaway turn. `preview/logs` holds the preview servers' logs
    /// (Plan L): a failure DM points the setter at it.
    ///
    /// `wt` and `progress` are not among them (Ruling C5b-8, FW-B2): an item's worktree, its progress file and its git admin dir
    /// (`.git/worktrees/<KEY>`) are live content, readable only by the item's live reader set (C5b-5: the lease holder, else
    /// the assignee, plus the reviewer). `SandboxScope.forTurn` mounts exactly those of the items the turn's agent reads live
    /// (`liveReadKeys`); every other item's stay unreadable, at the filesystem layer as at the engine's.
    public static let readableDotBrahma = ["artifacts", "handoffs", "releases", "resources/company", "kb", "ext",
                                    "hooks", "cache/shared", "preview/logs"]

    /// Mach services no sandboxed command may look up: the Keychain, the pasteboard, screen capture, LaunchServices (`open`),
    /// Apple events (`osascript`), accessibility, TCC, cfprefsd (preference writes land outside the sandbox), and the others
    /// explained in the list.
    static let deniedServices: [(prefix: Bool, name: String)] = [
        (false, "com.apple.SecurityServer"), (false, "com.apple.securityd.xpc"), (false, "com.apple.pasteboard.1"),
        (true, "com.apple.screencapture"), (false, "com.apple.coreservices.launchservicesd"),
        (false, "com.apple.coreservices.appleevents"), (true, "com.apple.accessibility"), (false, "com.apple.tccd"),
        (false, "com.apple.cfprefsd.agent"), (false, "com.apple.cfprefsd.daemon"),
        // FSEvents could announce other processes' NSIRD_* staging names as they are created (fix round 3).
        (false, "com.apple.FSEvents"),
        // DiskArbitration mounts as root outside the sandbox for any client that can look it up: `hdiutil makehybrid` →
        // `attach -nomount` → `diskutil mount -mountPoint <dir>` laid an agent-built filesystem read-write over a data-home
        // directory the profile denies (fix round 8, probed), and a plain `hdiutil attach` auto-mounted at /Volumes. With the
        // lookup denied neither attaches or mounts anything; `file-mount` below stops a direct `mount_*`.
        (false, "com.apple.DiskArbitration.diskarbitrationd"),
        // sysmond describes every process of the Mac, arguments included, to a client Apple entitled, and it answers from
        // outside the sandbox, past the process rules below. `pgrep` and `pkill` are such clients and ask nothing else, so
        // inside a run they fail for its own children too. No narrower rule exists: the lookup is all or nothing.
        (false, "com.apple.sysmond"),
    ]

    // `tmutil` is denied (mount-escape audit, round 9): `tmutil localsnapshot` creates a system APFS local snapshot of every
    // volume from inside the sandbox (it carries the VFS-snapshot entitlement and needs no root), an effect outside the
    // command's writable area that the profile otherwise does not stop. Mounting such a snapshot to read a denied path is
    // separately blocked (`mount_apfs -s` is a client-side `mount(2)`, caught by `file-mount`), so this is a side-effect /
    // persistence concern, not a path-read escape; denying the entitled CLI closes the demonstrated route.
    //
    // Copies (security review of b334c09, probed on macOS 26.2): the deny is by path, and Seatbelt has no filter on the
    // exec TARGET's code signature. `(signing-identifier …)` on `process-exec` compiles but matches the CALLING process (it
    // stopped /bin/sh exec'ing bash, and never the named tool), so it is not used. A plain `cp` of any of these is still
    // refused: AMFI launch constraints SIGKILL a platform binary run off the sealed system volume. An x86_64-thinned,
    // ad-hoc re-signed copy does run (Rosetta), but it carries no restricted entitlement (AMFI kills it if it keeps one) and no
    // setuid. Its capability is then the same as code the command builds itself, which only the resource rules (mach-lookup,
    // file, network) contain. Pinned by `copiesOfDeniedExecutablesAreKilledAtExec` and
    // `reSignedCopiesOfDeniedExecutablesLoseTheirPrivilege`.
    static let deniedExecutables = ["/usr/bin/osascript", "/usr/bin/open", "/bin/launchctl", "/usr/bin/security", "/usr/bin/sudo",
                                    "/usr/sbin/screencapture", "/usr/bin/crontab", "/usr/bin/at", "/usr/bin/tmutil"]

    /// The sysctls that answer about a process by its pid (its arguments and environment, its `kinfo_proc`) and the process
    /// table. The kernel lets one through when EITHER `sysctl-read` allows the name OR `process-info-pidinfo` allows the
    /// target, so every profile denies both: the names here, the targets with `process-info*`. A run's own processes stay
    /// readable through the second. The name Seatbelt sees ends in the pid, so only a prefix matches it.
    static let processSysctls = ["kern.proc.", "kern.procargs.", "kern.procargs2."]
    static var processSysctlDeny: String {
        "(deny sysctl-read " + processSysctls.map { "(sysctl-name-prefix \(quote($0)))" }.joined(separator: " ") + ")"
    }

    /// What a GUI app built by a check (or previewed) needs to draw.
    static let toolchainServices = ["com.apple.windowserver.active", "com.apple.CARenderServer", "com.apple.dock.server",
                                    "com.apple.fonts"]

    /// Read-only places of the toolchain under the owner's home (the home itself is otherwise unreadable).
    /// `~/Library/Caches/org.swift.swiftpm` (git mirrors of the owner's package dependencies, private ones included) is not
    /// read (fix round 3). A check that has to resolve packages through it fails; the role text tells check authors so
    /// ("resolving a package needs a cache the sandbox denies").
    static let toolchainHomeReads = ["Library/Developer", "Library/org.swift.swiftpm", ".npm"]

    /// Entries of the per-user temp dir the toolchain reads and writes (regexes after `^<T>/`, already escaped): the
    /// item-replacement directories Foundation stages atomic writes in for the SwiftPM front ends,
    /// xcodebuild and its build service (`TemporaryItems/NSIRD_<process>_<random>`, whatever TMPDIR says). Found from the
    /// sandbox's violation log: without them `swift build` fails reading back `output-file-map.json` and xcodebuild cannot
    /// save its PIF cache. Residual: the owner's own builds by the same tools stage there too.
    static let toolchainTempEntries = ["TemporaryItems/NSIRD_(swift-(build|package|test|run)|xcodebuild|SWBBuildService)_"]

    /// Entries of the per-user temp dir the toolchain reads and never writes: the owner's xcrun lookup cache. A run keeps its
    /// lookups in a cache of its own (`SeatbeltRunner`); a tool that starts without that variable still finds the owner's
    /// answers, and only cannot add to them.
    static let toolchainTempReads = [ToolPaths.xcrunCacheName]

    /// SwiftBuild's per-link scratch directory (fix rounds 1 and 2 of the Xcode toolchain fix, security reviews of e05e4846
    /// and 92ce3ba5). Swift 6.4's build system (behind the SwiftPM front ends and xcodebuild, under CLT and Xcode alike) runs
    /// `mkdtemp("<T>/TemporaryDirectory.XXXXXX")` and creates an empty `.keep-directory` in it at every link step, in `<T>`
    /// whatever TMPDIR says (Foundation's `NSTemporaryDirectory()` ignores TMPDIR on Darwin, and no environment variable moves
    /// it, probed). If that is denied the link fails with a bare `error: permissionDenied`.
    ///
    /// Many tools share this name pattern: the owner's builds leave thousands of these dirs in `<T>`, some holding
    /// `*.LinkFileList` and sources. Their names can be guessed by `stat`. So the check may only CREATE these names, and
    /// cannot change an existing entry, except as noted below (`toolchainTempCreateRules`, after the write rule; these names are not in the write
    /// allowance or any read allowance):
    /// - `(allow file-write-create …)` for a new `<T>/TemporaryDirectory.<name>` and a `.keep-directory` directly in one.
    ///   Every other write operation on them (data, unlink, rename, mode, ACL, owner, flags, xattr, times) stays denied by
    ///   the write rule. The explicit deny of the common ones is a second layer;
    /// - nothing but a directory or a regular file may be created there (no symlink, fifo or socket).
    /// Case-insensitive matching (APFS) is harmless: `TEMPORARYDIRECTORY.x` matches the regexes no differently from the
    /// spelling the owner's tools use, and the denies cover every spelling the allowance does.
    /// Residual: a check can create new `TemporaryDirectory.*` entries, or move or clone its own files and trees in under
    /// a fresh name (and write into a file through the descriptor that created it). It cannot read, change or delete
    /// them afterwards, so they pile up in `<T>` as litter, like the owner's own builds' leftovers. No owner tool opens a
    /// name it did not mkdtemp itself (mkdtemp fails on an existing name). Also residual (re-review of a369f796): in an
    /// existing owner `TemporaryDirectory.X` that has no `.keep-directory`, a check can create `X/.keep-directory` (a file
    /// with any content written through the creating descriptor, a directory, its own tree renamed in, or a clone), which
    /// also bumps X's mtime. It must guess X blind with `stat`, cannot touch X's other entries, and no tool reads a
    /// `.keep-directory`, so the impact is low (pinned by `toolchainCanCreateSwiftBuildTemporaryDirectoryOnly`). Follow-up (not done): an engine sweep of
    /// check-created entries. Probed live: a real `swift build` and xcodebuild still link under these rules.
    static let toolchainTempCreateEntries = ["TemporaryDirectory\\.[A-Za-z0-9]+(/\\.keep-directory)?$"]

    /// The rules after the write rule that allow `toolchainTempCreateEntries` for creation only (`t` is `<T>`, escaped).
    static func toolchainTempCreateRules(_ t: String) -> [String] {
        let any = "(regex #\"^\(t)/TemporaryDirectory\\.\")"
        return ["(allow file-write-create " + toolchainTempCreateEntries.map { "(regex #\"^\(t)/\($0)\")" }.joined(separator: " ") + ")",
                "(deny file-write-data file-write-unlink file-write-mode file-write-owner file-write-flags file-write-xattr "
                    + "file-write-times \(any))",
                "(deny file-write-create (require-all \(any) (require-not (require-any (vnode-type DIRECTORY) (vnode-type REGULAR-FILE)))))"]
    }

    /// Subpaths of the per-user Darwin cache (`C`) the toolchain reads: only Xcode's cached build-system specifications and
    /// plug-in cache (xcodebuild). Read-only. `C/clang` (clang's and swiftc's default implicit module cache, whose `.pcm` files
    /// embed the text of every header built there, the owner's own included) is not readable: compiler caches are
    /// redirected per run (`CLANG_MODULE_CACHE_PATH`), and `C` is never written.
    static let toolchainCacheReads = ["com.apple.DeveloperTools"]

    /// `proxyPort` is the egress proxy's port (`.outbound` and `.loopbackListen`; ignored for `.none`). `marker`, when set, is
    /// a per-run unique mach global name the profile allows (and no service answers), so the engine can recognize the run's
    /// processes afterwards by their sandbox alone (B-I4).
    ///
    /// The policy's own paths are rendered exactly as `SandboxPolicyCheck` validated them (`ValidatedPolicy`): nothing of the
    /// policy is resolved here, so a link planted between the check and the render cannot put its target into the profile
    /// (Task 7, obligation d; Plan S Task S7 makes it structural, spec §6.3.3). Baseline paths were resolved when the baseline
    /// was built (`SandboxBaseline`, Ruling S7-R3): this render resolves nothing at all, of the policy or of the baseline.
    public static func render(_ policy: ValidatedPolicy, baseline: SandboxBaseline, proxyPort: UInt16?, marker: String? = nil) -> String {
        if let confinement = policy.confined {
            return renderConfined(confinement, readable: policy.readable, network: policy.network, proxyPort: proxyPort, marker: marker)
        }
        func subpath(_ p: String) -> String { "(subpath \(quote(p)))" }
        func unique(_ paths: [String]) -> [String] {
            var seen = Set<String>()
            return paths.filter { seen.insert($0).inserted }
        }
        let writable = unique(policy.writable)
        let readable = unique(policy.readable)
        let home = baseline.userHome.path

        var lines = ["(version 1)", "(allow default)"]
        // The per-user Darwin folder (`/private/var/folders/<a>/<b>`: T, C and 0) holds the engine's and every app's
        // temporary files; it is unreadable like the home (A-I1), except the toolchain's own entries below.
        let darwinUser = baseline.darwinUserDir.map { [$0.path] } ?? []
        lines.append("(deny file-read-data " + (unique([home, "/Volumes"] + baseline.engineHomes.map(\.path) + darwinUser)).map(subpath).joined(separator: " ") + ")")

        var reads = (readable + writable).map(subpath)
        var writes: [String] = []
        var tempCreateRules: [String] = []
        if policy.toolchain {
            reads += toolchainHomeReads.map { subpath(home + "/" + $0) }
            reads.append(subpath(baseline.toolchainApp))
            if let cache = baseline.darwinUserCache?.path {
                // Read-only, narrowed to the two subpaths the toolchain needs; `C` is never written (compiler caches are
                // redirected per-run via the environment).
                reads += toolchainCacheReads.map { subpath(cache + "/" + $0) }
            }
            if let temp = baseline.darwinUserTemp?.path {
                // SwiftPM's atomic writes, which Foundation stages in the per-user temp dir whatever TMPDIR says
                // (`<T>/TemporaryItems/NSIRD_<process>_<random>`): only SwiftPM's own. xcrun's cache: read only.
                func inTemp(_ entry: String) -> String { "(regex #\"^\(regexEscape(temp))/\(entry)\")" }
                let temps = toolchainTempEntries.map(inTemp)
                writes.insert(contentsOf: temps, at: 0)
                reads += toolchainTempReads.map(inTemp) + temps
                // SwiftBuild's per-link `TemporaryDirectory.<random>`: created only, never read, never changed (the
                // rules after the write rule).
                tempCreateRules = toolchainTempCreateRules(regexEscape(temp))
            }
        }
        if !reads.isEmpty { lines.append("(allow file-read-data " + unique(reads).joined(separator: " ") + ")") }

        // Every company workspace the policy reads or writes nothing inside of is denied like a protected path.
        let mine = readable + writable
        let others = baseline.companyWorkspaces.map(\.path).filter { ws in !mine.contains { SandboxPath.isInside($0, ws) } }

        // Final review I1: in a company workspace the policy does read, its `.brahma` is read like a sandboxed turn reads it
        // (`readableDotBrahma`, shared with `SandboxScope.forTurn`): every other part (other agents' homes, labs and notes, extension review pages,
        // `ext-try` copies, trash, plans, the engine's own places, and since C5b-8 every item's worktree and progress file) is
        // unreadable, whatever exists there now or later. A policy
        // entry inside `.brahma` keeps its own reads. `.brahma` itself stays stat-able (path walks), never listable. The
        // protected denies below still win over these re-allowances.
        var hidden: [String] = [], reallowed: [String] = [], statOnly: [String] = []
        for ws in unique(baseline.companyWorkspaces.map(\.path)) where !others.contains(ws) {
            let dot = ws + "/.brahma"
            // Both spellings, taken when the baseline was built (`SandboxBaseline.dotBrahma`): should `.brahma` ever be a
            // link, what it names is hidden whole (nothing is re-allowed there).
            hidden += baseline.dotBrahma[ws] ?? [dot]
            statOnly.append(dot)
            reallowed += readableDotBrahma.map { dot + "/" + $0 }
            reallowed += mine.filter { SandboxPath.isInside($0, dot) }
        }
        // C5b-8 (FW-B2): what the policy hides inside trees it reads (a turn's `.git/worktrees`), the same way: the policy's
        // own entries inside it stay readable.
        // Each is the validated (already resolved) string, rendered as is (nothing is resolved here).
        for place in unique(policy.hiddenReads) {
            hidden.append(place)
            statOnly.append(place)
            reallowed += mine.filter { SandboxPath.isInside($0, place) && SandboxPath.key($0) != SandboxPath.key(place) }
        }
        if !hidden.isEmpty {
            lines.append("(deny file-read* file-read-data " + unique(hidden).map(subpath).joined(separator: " ") + ")")
            lines.append("(allow file-read-metadata " + unique(statOnly).map { "(literal \(quote($0)))" }.joined(separator: " ") + ")")
            if !reallowed.isEmpty {
                lines.append("(allow file-read* file-read-data " + unique(reallowed).map(subpath).joined(separator: " ") + ")")
            }
        }
        // `protected` already holds each path as given and resolved (`SandboxBaseline`).
        let protected = unique(baseline.protected.map(\.path) + others)
        if !protected.isEmpty { lines.append("(deny file-read* file-read-data " + protected.map(subpath).joined(separator: " ") + ")") }
        // Plan S Task S7b fix round 2 (B19): the policy's own read denies (a turn-mirroring policy's sibling item worktrees,
        // inside the `.brahma/wt` the re-allowance above opens), after every read allowance so they win, `file-read-data`
        // named explicitly for the reason the protected rule names it.
        let deniedReads = unique(policy.denyRead)
        if !deniedReads.isEmpty { lines.append("(deny file-read* file-read-data " + deniedReads.map(subpath).joined(separator: " ") + ")") }

        let allowedWrites = writable.map(subpath) + writes + ["(literal \"/dev/null\")", "(literal \"/dev/tty\")",
                                                             "(literal \"/dev/dtracehelper\")", "(regex #\"^/dev/fd/\")"]
        lines.append("(deny file-write* (require-not (require-any " + allowedWrites.joined(separator: " ") + ")))")
        lines += tempCreateRules
        // The policy's write denies inside its writable entries (a turn-mirroring policy's `denyWrite`), after the write rule
        // and every write allowance (no `allow` of a write follows them; `recheck` refuses them with the toolchain, whose temp
        // allowances these follow anyway), so they win over the entry around them; a hard link is a write too (it would give
        // the file a writable name), so it is denied with them. Canary only: an ancestor's rename inside the writable entry is
        // not refused (`SandboxPolicy.denyWrite`).
        let deniedWrites = unique(policy.denyWrite)
        if !deniedWrites.isEmpty { lines.append("(deny file-write* file-link " + deniedWrites.map(subpath).joined(separator: " ") + ")") }
        // A hard link would give a file the command cannot read a readable name inside a writable entry, and a clone
        // (`clonefile`, `cp -c`) a single-link copy of it that passes the engine's `EngineFiles.copyProblem`. Seatbelt already
        // refuses both for a source the command may not read (probed, fix round 5); this says so explicitly. A hard link is
        // denied for every source outside the writable entries (`file-link` is checked on both of its paths; copying is for
        // `cp`). A clone is denied for every source outside what the command may read (writable, readable, the toolchain's
        // reads): cloning a readable file is no worse than copying it, and callers that clone first and fall back only on
        // specific errors (Rust's `fs::copy`) keep working (fix round 6, NB5). Links and clones inside a writable entry work.
        lines.append("(deny file-link (require-not (require-any " + writable.map(subpath).joined(separator: " ") + ")))")
        lines.append("(deny file-clone (require-not (require-any " + unique(writable.map(subpath) + reads).joined(separator: " ") + ")))")
        // Fix round 7 (S13, NB5-regression): the clone allowance is the readable entries MINUS the protected paths, the
        // other companies' workspaces and the data home, said by explicit denies after the allowance. And a directory clone
        // copies the whole hierarchy in the kernel while Seatbelt checks only its top (probed: `clonefile(R)` copied a
        // read-denied `R/prot/s`, which `cat` then printed), so a directory is clonable only from inside a writable entry,
        // which holds nothing the command may not read (`validate` keeps protected paths, other workspaces and the data
        // home's other parts out of every writable entry). A file clone from a readable entry still works (Rust's
        // `fs::copy`); `fclonefileat` on a directory descriptor is caught by the same rule (probed).
        let writableAny = "(require-any " + writable.map(subpath).joined(separator: " ") + ")"
        lines.append("(deny file-clone (require-all (vnode-type DIRECTORY) (require-not \(writableAny))))")
        // The data home's own entries in the policy keep their clone rights (fix round 8): a check's checkout inside it (it
        // clones inside itself), and a readable entry inside it (BRAHMA_WORKSPACES under BRAHMA_HOME), whose files the
        // command can read anyway. `validate` keeps every entry from containing the data home, so nothing else of it is
        // inside them; directory clones from a readable entry stay denied by the rule above, and protected paths and other
        // workspaces by the one below.
        let ownAny = "(require-any " + unique(writable + readable).map(subpath).joined(separator: " ") + ")"
        if !protected.isEmpty { lines.append("(deny file-clone " + protected.map(subpath).joined(separator: " ") + ")") }
        // B19: what the policy may not read it may not clone either.
        if !deniedReads.isEmpty { lines.append("(deny file-clone " + deniedReads.map(subpath).joined(separator: " ") + ")") }
        if !hidden.isEmpty {
            // The hidden parts of `.brahma` (I1) are not clonable either.
            if reallowed.isEmpty {
                lines.append("(deny file-clone " + unique(hidden).map(subpath).joined(separator: " ") + ")")
            } else {
                lines.append("(deny file-clone (require-all (require-any " + unique(hidden).map(subpath).joined(separator: " ")
                    + ") (require-not (require-any " + unique(reallowed).map(subpath).joined(separator: " ") + "))))")
            }
        }
        let engineHomes = unique(baseline.engineHomes.map(\.path))
        if !engineHomes.isEmpty {
            // A check's own checkout under the data home stays clonable inside itself.
            lines.append("(deny file-clone (require-all (require-any " + engineHomes.map(subpath).joined(separator: " ") + ") (require-not \(ownAny))))")
        }
        // Mounts (fix round 7 audit, probed): `hdiutil attach -mountpoint <readable dir>` from inside the sandbox had
        // DiskArbitration (outside it) mount an agent-made image over a directory the command may only read, replacing what
        // the engine and the owner see there after the run. Seatbelt's `file-mount` check stops a `mount(2)` made inside the
        // sandbox only; DiskArbitration mounts from outside it, so its lookup is denied too (`deniedServices`, round 8).
        lines.append("(deny file-mount file-unmount file-mount-update)")
        // A run may signal and inspect its own processes only, and they are the ones under its own sandbox (`same-sandbox`:
        // this one run, not another run with the same profile text), in whatever process group or session. `(target others)`
        // drew that line at the caller's process group, which a command can change, and it refused a run's own child that had
        // started a session. Inspection covers open files and pid info (so `lsof -p <owner pid>` cannot find the NSIRD_*
        // staging names of another process's in-flight atomic saves), arguments and environment, and task ports. Listing pids
        // alone stays allowed: without it `lsof` finds nothing, not even for the pid of a run's own child. It tells a run which
        // pids exist. (`pgrep` and `pkill` fail either way: `com.apple.sysmond` above.)
        lines.append("(deny signal (require-not (target same-sandbox)))")
        lines.append("(deny process-info* (require-not (target same-sandbox)))")
        lines.append("(allow process-info-listpids)")
        lines.append("(deny mach-priv-task-port mach-task-name (require-not (target same-sandbox)))")
        // `ptrace`: an attached process can be stopped and killed, whatever the signal rule says.
        lines.append("(deny system-debug (require-not (target same-sandbox)))")
        // Priorities (`renice`, and the background state, which also throttles disk and network).
        lines.append("(deny system-sched (require-not (target same-sandbox)))")
        // Freezing, thawing, and shutting the sockets of a process by its pid. Seatbelt is not told the target here: the rule
        // with the `same-sandbox` filter refuses a run's own children as well, so the plain one says what happens.
        lines.append("(deny system-suspend-resume)")
        lines.append(processSysctlDeny)
        lines.append("(deny mach-lookup " + deniedServices.map { "(\($0.prefix ? "global-name-prefix" : "global-name") \(quote($0.name)))" }
            .joined(separator: " ") + ")")
        lines.append("(deny process-exec " + deniedExecutables.map { "(literal \(quote($0)))" }.joined(separator: " ") + ")")
        // launchd asks the sandbox before it imports a job from a sandboxed caller (`launchctl submit`/`bootstrap`, or any code
        // speaking its protocol), and `job-creation` is not part of `(allow default)`: the kernel logs `deny(1) job-creation`
        // under a bare allow-default profile, and only an explicit `(allow job-creation)` let a submit through (probed, macOS
        // 26.2). So job creation was already refused; this makes the refusal explicit, so no later allow or OS default
        // change can open it. A re-signed `launchctl` copy (which the path deny above cannot stop) is refused here.
        lines.append("(deny job-creation)")
        if policy.toolchain {
            lines.append("(allow mach-lookup " + toolchainServices.map { "(global-name \(quote($0)))" }.joined(separator: " ") + ")")
        }
        // The per-run marker: a unique global name no service answers, so the engine can identify the run's processes by
        // their sandbox after the run, even one that deleted its own checkout (B-I4).
        // Under `(allow default)` any unlisted mach name is allowed, so every other run's marker is denied first: only this
        // run's own name is allowed. The probe also checks a sibling name (`marker + ".not"`) that must be denied, so a
        // foreign sandbox that allows every lookup never reads as this run's.
        if let marker {
            lines.append("(deny mach-lookup (global-name-prefix \(quote(SeatbeltRunner.markerPrefix))))")
            lines.append("(allow mach-lookup (global-name \(quote(marker))))")
        }
        lines.append("(deny network*)")
        if policy.allowedDomains != nil, let proxyPort {
            lines.append("(allow network-outbound (remote ip \(quote("localhost:\(proxyPort)"))))")
        }
        let ports = policy.loopbackPorts
        if !ports.isEmpty {
            lines.append("(allow network-bind network-inbound " + ports.map { "(local ip \(quote("localhost:\($0)")))" }.joined(separator: " ") + ")")
            lines.append("(allow network-outbound " + ports.map { "(remote ip \(quote("localhost:\($0)")))" }.joined(separator: " ") + ")")
        }
        // Plan S Task S8: a helper's one loopback port, outbound only; no proxy port (`allowedDomains` is nil for it).
        for port in policy.network.connectPorts {
            lines.append("(allow network-outbound (remote ip \(quote("localhost:\(port)"))))")
        }
        // Plan R D-R12 (ruling R-R1): the engine's control socket. Last, so no allow above can reopen it (last match wins).
        lines += engineSocketRules(engineHomes: baseline.engineHomes.map(\.path), writable: policy.writable)
        return lines.joined(separator: "\n") + "\n"
    }

    /// The engine's run directory in each data home (`BrahmaPaths.runDir`) and its control socket there
    /// (`BrahmaPaths.serviceSocket`); `CanaryProbeTests.kernelNamesAreTheEnginePaths` pins both to the engine's paths.
    static let engineRunDirectory = "run"
    static let engineSocketName = "engine.sock"

    /// Plan R Task 18 (SVC-8, ruling R-R1): the last rules of every open profile, for each engine home `H` and its run
    /// directory `R` (resolved with the baseline, never an alias spelling (`SandboxPolicyCheck.recheck`), rendered as is,
    /// quoted):
    /// - `(deny network-outbound (remote unix-socket (subpath R)) (subpath R))`: no connect to any Unix socket in `R`, the
    ///   engine's `engine.sock` included. Both filter forms Seatbelt accepts for a socket's path are named (probed on macOS
    ///   27.2: each alone refuses the connect). Seatbelt judges the socket's real path, so a relative path, a symbolic or hard
    ///   link, or another case of the name are refused alike (`SeatbeltProfileProcessTests.everySpellingIsDenied`). A
    ///   file-read or file-write deny does not stop a connect (probed), hence this rule.
    /// - `(deny file-write* …)`: nothing in `R` is written except inside the policy's own writable entries there (a check's
    ///   checkout or export, `run/checkouts/<id>`, `run/exports/<id>`): not the socket (removed, renamed, touched, or made
    ///   anew by a sandboxed listener bound to its name, which would answer the app), not `service.lock`, `service-starts` or
    ///   any other file of the engine's, and no new entry. `R` itself, the socket, `H` and every ancestor of `H` are named as
    ///   literals too, so none can be renamed, removed or re-moded (a rename of `H` or of a parent would move `R` from under
    ///   these paths); a literal names that entry only, not what is inside it. A policy entry never contains `R`
    ///   (`SandboxPolicyCheck.recheck`), so an exception never reopens it.
    /// Defense in depth: `(deny network*)` above already refuses every Unix socket (no allowance names one), and the write
    /// rule every write outside the policy's writable entries; these hold if a later allowance is ever broader.
    ///
    /// Only the rendering engine's own homes (`SandboxBaseline.engineHomes`) are named: a runner validating against
    /// `SandboxBaseline.owner()` (no engine home) renders none.
    static func engineSocketRules(engineHomes: [String], writable: [String]) -> [String] {
        var seen = Set<String>()
        let homes = engineHomes.filter { seen.insert($0).inserted }
        guard !homes.isEmpty else { return [] }
        let runs = homes.map { $0 + "/" + engineRunDirectory }
        // Every writable entry is named as an exception, not only those inside `R`: one outside it excepts nothing there, and
        // the form stays the same wherever the policy's places lie (`SeatbeltDenyRules.shape` ignores paths, not forms). A
        // policy always has one (`SandboxPolicyCheck.recheck`).
        let exceptions = writable.map { "(subpath \(quote($0)))" }.joined(separator: " ")
        let filters = runs.map { run in
            writable.isEmpty ? "(subpath \(quote(run)))" : "(require-all (subpath \(quote(run))) (require-not (require-any \(exceptions))))"
        }
        var literals: [String] = []
        var named = Set<String>()
        func literal(_ path: String) { if named.insert(path).inserted { literals.append("(literal \(quote(path)))") } }
        for (home, run) in zip(homes, runs) {
            literal(run); literal(run + "/" + engineSocketName); literal(home)
            var parent = home
            while let split = PathBytes.splitAtLastSlash(parent), !split.head.isEmpty {
                parent = split.head
                literal(parent)
            }
        }
        return ["(deny network-outbound " + runs.map { "(remote unix-socket (subpath \(quote($0)))) (subpath \(quote($0)))" }.joined(separator: " ") + ")",
                "(deny file-write* " + (filters + literals).joined(separator: " ") + ")"]
    }

    /// The system trees a confined run reads (the PDF reader, every `brahma-helper` call, Ruling S8-R1). Nothing else of
    /// the system is readable; each entry says why it is needed.
    static let confinedSystemReads: [(path: String, why: String)] = [
        ("/System", "the dyld shared cache and every system framework (Foundation, CoreFoundation, libSystem's parts) are mapped from here"),
        ("/usr/lib", "dyld itself, libSystem's dylibs and the Swift runtime (/usr/lib/swift) a Swift program loads at start"),
        ("/usr/share", "ICU's and the time zone data Foundation reads (/usr/share/icu, zoneinfo)"),
        ("/Library/Apple", "the system's cryptex-delivered parts some system libraries resolve through (/Library/Apple/System)"),
        ("/private/var/db/timezone", "the time zone database /etc/localtime links into"),
    ]

    /// Single system files a confined run reads, each with its reason.
    static let confinedSystemFiles: [(path: String, why: String)] = [
        ("/private/etc/localtime", "the local time zone (a link into /private/var/db/timezone) libSystem's time functions read"),
        ("/dev/urandom", "randomness: Swift's hashing seed and Foundation's UUIDs"),
        ("/dev/random", "randomness, the same, for code that opens /dev/random"),
    ]

    /// Directories a confined run may only stat (never list or read): the firmlinked roots a path walk passes through.
    static let confinedStatOnly: [(path: String, why: String)] = [
        ("/private", "the real parent of /tmp, /var and /etc: a path walk (getcwd, a resolved call dir) passes through it"),
        ("/private/var", "the real parent of the per-user temp dirs and the time zone database"),
        ("/private/tmp", "a path walk through /tmp"),
        ("/private/etc", "the parent of /etc/localtime"),
        ("/tmp", "the /tmp link itself"),
        ("/var", "the /var link itself"),
        ("/etc", "the /etc link itself"),
    ]

    /// Mach services a confined run may look up besides its own marker: none. A `brahma-helper` starts, decodes, runs its op
    /// and answers with no mach service at all (spec §6.4.6: "no mach service except the marker"), proven live by
    /// `HelperLiveTests` (`helperProfileIsDenyDefault`, `selftestDeniesOutsideReach`) and `HelperBenchTests`. An op that
    /// provably needs one (S9–S12) adds it here with its reason, and only for its own run.
    static let confinedMachServices: [(name: String, why: String)] = []

    /// C2b fix round 3 (m-C): a deny-default profile for one engine helper, written out in full (no system profile imported).
    /// Since Plan S Task S8 fix round 1 (Ruling S8-R1) every `brahma-helper` call renders through here too:
    /// - run only `confinement.executables` (the helper itself, which `sandbox-exec` execs in place) and its
    ///   `childExecutables` (the extension point for S9–S12: an op's own tool, git, unzip or curl, from `ToolPaths`); fork only
    ///   when there is such a tool; no shell, no other program;
    /// - read the system's trees and files above (`confinedSystemReads`, `confinedSystemFiles`), the programs,
    ///   `confinement.readableFiles` and `listableDirectories` (the directory itself), every tree in `readable` (a helper
    ///   call's places: its targets, the engine's places, the helper's own directory) and every `writableTrees` entry; stat
    ///   only the ancestors of those paths and `confinedStatOnly`;
    /// - map code only from `/System`, `/usr/lib` and the programs;
    /// - write only `confinement.writableFiles`, every `writableTrees` entry (a helper's call dir), `/dev/null` and its own
    ///   descriptors;
    /// - the network: nothing for `.none`; for `.loopbackConnect(port)` one outbound loopback port; for `.outbound` only
    ///   the egress proxy's port when one is given (none until S9b brings `httpsProbe`'s proxy);
    /// - no IPC, no mach service except `confinedMachServices` (none) and the run's marker (`marker`), no signals but to
    ///   itself (and, with a child tool, to the run's own processes: it must be able to stop that tool), no job creation:
    ///   denied by `(deny default)`;
    /// - no inspection of any process but itself, denied by name: `(deny default)` does not cover `process-info*` (measured
    ///   on macOS 27.2), and `(allow sysctl-read)` would hand out the per-pid sysctls (`processSysctls`).
    static func renderConfined(_ confinement: SandboxConfinement, readable: [String], network: SandboxNetwork = .none,
                               proxyPort: UInt16? = nil, marker: String?) -> String {
        func literal(_ p: String) -> String { "(literal \(quote(p)))" }
        func subpath(_ p: String) -> String { "(subpath \(quote(p)))" }
        var seen = Set<String>()
        let programs = (confinement.executables + confinement.childExecutables).map(\.path).filter { seen.insert($0).inserted }
        let files = confinement.readableFiles.map(\.path) + confinement.listableDirectories.map(\.path)
        let writes = confinement.writableFiles.map(\.path)
        let trees = confinement.writableTrees.map(\.path)
        var lines = ["(version 1)", "(deny default)"]
        if !programs.isEmpty { lines.append("(allow process-exec " + programs.map(literal).joined(separator: " ") + ")") }
        // The extension point (S9–S12): a run that starts a tool of its own may fork; one that does not, never.
        if !confinement.childExecutables.isEmpty { lines.append("(allow process-fork)") }
        lines.append("(allow signal (target \(confinement.childExecutables.isEmpty ? "self" : "same-sandbox")))")
        lines.append("(allow sysctl-read)")
        lines.append("(deny process-info*)")
        lines.append("(allow process-info* (target self))")
        lines.append(processSysctlDeny)
        lines.append("(allow system-fcntl (fcntl-command F_ADDFILESIGS_RETURN F_CHECK_LV F_GETPATH))")
        let ancestors = (programs + files + writes + readable + trees).map { "(path-ancestors \(quote($0)))" }
        lines.append("(allow file-read-metadata " + (confinedStatOnly.map { literal($0.path) } + ancestors).joined(separator: " ") + ")")
        lines.append("(allow file-read* " + ([literal("/")] + confinedSystemReads.map { subpath($0.path) }
            + confinedSystemFiles.map { literal($0.path) }
            + (programs + files).map(literal) + (readable + trees).map(subpath)).joined(separator: " ") + ")")
        lines.append("(allow file-map-executable (subpath \"/System\") (subpath \"/usr/lib\") " + programs.map(literal).joined(separator: " ") + ")")
        lines.append("(allow file-read-data file-write-data (literal \"/dev/null\") (subpath \"/dev/fd\"))")
        let allowedWrites = writes.map(literal) + trees.map(subpath)
        if !allowedWrites.isEmpty { lines.append("(allow file-write* " + allowedWrites.joined(separator: " ") + ")") }
        switch network {
        case .none, .loopbackListen:
            break   // `.loopbackListen` never reaches a confined render (`SandboxPolicyCheck` refuses it)
        case .loopbackConnect(let port):
            lines.append("(allow network-outbound (remote ip \(quote("localhost:\(port)"))))")
        case .outbound:
            if let proxyPort { lines.append("(allow network-outbound (remote ip \(quote("localhost:\(proxyPort)"))))") }
        }
        let services = confinedMachServices.map { "(global-name \(quote($0.name)))" } + (marker.map { ["(global-name \(quote($0)))"] } ?? [])
        if !services.isEmpty { lines.append("(allow mach-lookup " + services.joined(separator: " ") + ")") }
        return lines.joined(separator: "\n") + "\n"
    }

    /// An SBPL string literal: `\` and `"` escaped, so the string can never end early.
    static func quote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// `s` with every regex metacharacter escaped, for a `#"…"` regex literal (the path is refused if it holds `"`).
    static func regexEscape(_ s: String) -> String {
        var out = ""
        for ch in s {
            if "\\.^$|?*+()[]{}".contains(ch) { out.append("\\") }
            out.append(ch)
        }
        return out
    }
}
