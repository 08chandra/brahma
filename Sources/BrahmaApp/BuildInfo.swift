/// This executable's build (Plan R Task 14, ruling 22): what it says in `Hello` and in its status (`BuildStamp`). A plain
/// `swift build` says `"dev"`; `scripts/make-app.sh` writes the gitignored `BuildInfo+Stamp.swift` beside this file with the
/// `git describe --always --dirty` stamp and builds with `-DBRAHMA_STAMPED`. No build rewrites this tracked file.
enum BuildInfo {
    /// The app's marketing version (`CFBundleShortVersionString` in `make-app.sh`'s Info.plist).
    static let version = "0.2.0"
    #if !BRAHMA_STAMPED
    static let stamp = "dev"
    #endif
}
