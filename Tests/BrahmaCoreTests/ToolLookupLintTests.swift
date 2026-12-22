import Testing
import Foundation
@testable import BrahmaCore

/// The engine starts none of Apple's command line stubs (`/usr/bin/xcrun`, `git`, `swift`, `clang` …) itself:
/// `ToolPaths.systemXcrunFind` asks xcrun for the real program, without its lookup cache, and everything else starts what it
/// answered.
@Suite(.scratch) struct ToolLookupLintTests {
    static let stubs = ["xcrun", "git", "swift", "swiftc", "clang", "clang++", "cc", "c++", "gcc", "g++", "make", "gnumake", "ld", "lipo", "lldb",
                        "python3", "pip3", "strip", "strings", "size", "nm", "otool", "install_name_tool", "libtool", "ar", "ranlib", "m4"]

    @Test func stubsAreNamedInOnePlaceOnly() throws {
        var found: [String: Set<String>] = [:]
        for (path, text) in try SafetyLint.sources(under: "Sources", root: SafetyLintTests.root) {
            for stub in Self.stubs where text.contains("\"/usr/bin/\(stub)\"") { found[path, default: []].insert(stub) }
        }
        // `git` there is the stub's own name (`ToolPaths.gitShim`), which is refused as the engine's git.
        #expect(found == ["Sources/BrahmaSafety/Process/ToolPaths.swift": ["xcrun", "git"]])
    }
}
