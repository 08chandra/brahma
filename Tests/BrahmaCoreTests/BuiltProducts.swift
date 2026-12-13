import Foundation

/// A product the build put beside the test bundle (`brahma-helper`, `brahma-pdf`). The classic build puts the resource
/// bundle beside the products; the Swift Build backend (Swift 6.4+) nests it in `BrahmaCoreTests.xctest/Contents/Resources`,
/// so this walks up from the bundle until a directory holds an executable `name` (as `brahma`'s lookup does), and falls back
/// to the classic place.
func builtProduct(_ name: String) -> URL {
    let start = Bundle.module.bundleURL.deletingLastPathComponent()
    var dir = start
    for _ in 0..<5 {
        let candidate = dir.appending(path: name)
        if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
        dir = dir.deletingLastPathComponent()
    }
    return start.appending(path: name)
}
