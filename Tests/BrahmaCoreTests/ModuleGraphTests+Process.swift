import Testing
import Foundation

/// Plan R Task 1: `PackageManifest` reads `Package.swift` as text (unit tier); this checks that reading against SwiftPM's own,
/// `swift package dump-package` (a real process: process tier), so a manifest the text reading misreads cannot pass the graph
/// and lint-root guards. The dump runs with a scratch path of its own, never the build's `.build` (no lock shared with the
/// running `swift test`).
@Suite(.scratch, .processTier) struct ModuleGraphProcessTests {
    struct Dump: Decodable {
        struct Target: Decodable {
            let name: String
            let type: String
            let path: String?
            let dependencies: [[String: [Dependency?]]]
        }
        /// One element of `byName`/`target`/`product`: the name, or the platform condition (`null`, or an object) after it.
        enum Dependency: Decodable {
            case name(String), other
            init(from decoder: Decoder) throws {
                let c = try decoder.singleValueContainer()
                self = (try? c.decode(String.self)).map(Dependency.name) ?? .other
            }
        }
        let targets: [Target]
    }

    @Test func textReadingMatchesDumpPackage() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["swift", "package", "--package-path", PackageManifest.packageRoot.path, "--scratch-path", try tempDir().path,
                       "dump-package"]
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err; p.standardInput = FileHandle.nullDevice
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errors = err.fileHandleForReading.readDataToEndOfFile()
        TestReap.wait(p, limit: TestReap.runLimit)
        try #require(p.terminationStatus == 0, "\(String(decoding: errors, as: UTF8.self))")
        let dumped = try JSONDecoder().decode(Dump.self, from: data).targets.map { t in
            PackageManifest.Target(name: t.name, kind: PackageManifest.Kind(rawValue: t.type) ?? .regular, path: t.path,
                                   dependencies: t.dependencies.compactMap { entry -> String? in
                                       guard case .name(let n)? = entry.values.first?.first else { return nil }
                                       return n
                                   })
        }
        #expect(try PackageManifest.targets() == dumped)
    }
}
