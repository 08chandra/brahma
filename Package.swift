// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Brahma",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "BrahmaCore", targets: ["BrahmaCore"]),
        .executable(name: "brahma", targets: ["brahma"]),
        .executable(name: "brahma-pdf", targets: ["brahma-pdf"]),
        .executable(name: "brahma-helper", targets: ["brahma-helper"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
    ],
    targets: [
        // The one caller of the variadic `sandbox_check` (what another process's sandbox allows); a stub off macOS.
        .target(name: "CSandboxCheck"),
        // The safety kernel (Plan S): the path layer, the process primitives and the Seatbelt runtime. No GRDB, no engine types;
        // `CSandboxCheck` for `SandboxCheck` (what another process's sandbox allows). BrahmaCore re-exports it (`Exports.swift`).
        .target(name: "BrahmaSafety", dependencies: ["CSandboxCheck"]),
        // Plan R Task 2 (light split): the layers below BrahmaCore. BrahmaFoundation holds the paths, the engine lock, the turn
        // variables and the small utilities; BrahmaModel the model values (GRDB records). BrahmaCore re-exports both.
        .target(name: "BrahmaFoundation", dependencies: ["BrahmaSafety"]),
        .target(name: "BrahmaModel", dependencies: ["BrahmaFoundation", "BrahmaSafety", .product(name: "GRDB", package: "GRDB.swift")]),
        // Plan R Task 14 (SVC-4): the engine service's wire and its clients (the app's, the CLI's, `EngineSuspension`'s). Below
        // BrahmaCore, not re-exported: only what links it sees it.
        .target(name: "BrahmaEngineClient", dependencies: ["BrahmaSafety", "BrahmaFoundation", "BrahmaModel"]),
        .target(
            name: "BrahmaCore",
            dependencies: [.product(name: "GRDB", package: "GRDB.swift"), "BrahmaSafety", "BrahmaFoundation", "BrahmaModel",
                           // Plan R Task 16: the lock sites call `EngineSuspension` (module-graph.json allows the edge).
                           "BrahmaEngineClient"]
        ),
        // Plan R Task 15 (SVC-5): the engine service (host, locks, IPC server, auth, crash loop, log, tool environment). Not
        // re-exported; `brahma engine serve` (Task 17) and the app link it.
        .target(name: "BrahmaService", dependencies: ["BrahmaCore", "BrahmaEngineClient"]),
        // Platform owner-key hash store (macOS Keychain); kept out of BrahmaCore so the core stays portable.
        .target(name: "BrahmaKeychain", dependencies: ["BrahmaCore"]),
        .target(name: "BrahmaAppModel", dependencies: ["BrahmaCore", "BrahmaKeychain", "BrahmaEngineClient", "BrahmaService"]),
        // SpriteKit/Metal rendering of the live map: the only place besides BrahmaApp that imports AppKit or SpriteKit.
        .target(name: "BrahmaMapKit", dependencies: ["BrahmaAppModel"]),
        .executableTarget(name: "BrahmaApp", dependencies: ["BrahmaAppModel", "BrahmaKeychain", "BrahmaMapKit", "BrahmaEngineClient", "BrahmaService"]),
        .executableTarget(
            name: "brahma",
            dependencies: [
                "BrahmaCore", "BrahmaKeychain", "BrahmaEngineClient", "BrahmaService",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        // The sandboxed PDF extraction helper (C2b, ruling 33): PDFKit and CoreGraphics decode a PDF outside the engine, under
        // Seatbelt; BrahmaCore never parses a PDF. Foundation, PDFKit and CoreGraphics only (nothing of Brahma's own).
        .executableTarget(name: "brahma-pdf"),
        // Plan S Task S8: the sandboxed helper (spec §6.4.2) runs the engine's operations on agent-controlled data under
        // Seatbelt. It depends on the safety kernel alone, so no Store, no GRDB and no engine code ever runs inside the sandbox
        // (`KernelBoundaryTests.helperDependsOnlyOnKernel`).
        .executableTarget(name: "brahma-helper", dependencies: ["BrahmaSafety"]),
        // Plan R Task 1: what the test targets share: `MovedPaths` (where a pinned source path lives after Plan R's moves) only
        // (rev 4: permanently; each new test target keeps its own `TestScratch.swift` twin). No dependencies.
        .target(name: "BrahmaTestSupport", path: "Tests/BrahmaTestSupport"),
        .testTarget(name: "BrahmaSafetyTests", dependencies: ["BrahmaSafety"]),
        .testTarget(name: "BrahmaServiceTests", dependencies: ["BrahmaService", "BrahmaEngineClient", "BrahmaCore", "BrahmaModel", "BrahmaFoundation", "BrahmaSafety", "BrahmaTestSupport"]),
        .testTarget(
            name: "BrahmaCoreTests",
            dependencies: ["BrahmaCore", "BrahmaModel", "BrahmaFoundation", "BrahmaSafety", "BrahmaKeychain", "BrahmaService", "BrahmaTestSupport"],
            resources: [.copy("Fixtures")]
        ),
        // Plan R Task 17: the CLI's own tests (the `brahma engine` group, the frozen output); each test target keeps its own
        // `TestScratch.swift` twin.
        .testTarget(
            name: "BrahmaCLITests",
            dependencies: ["BrahmaTestSupport", "BrahmaCore", "BrahmaService", "BrahmaEngineClient", "BrahmaModel", "BrahmaFoundation",
                           "BrahmaSafety"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(name: "BrahmaAppModelTests", dependencies: ["BrahmaAppModel", "BrahmaModel", "BrahmaFoundation", "BrahmaKeychain", "BrahmaEngineClient", "BrahmaService", "BrahmaTestSupport"]),
        .testTarget(name: "BrahmaMapKitTests", dependencies: ["BrahmaMapKit", "BrahmaModel", "BrahmaFoundation", "BrahmaKeychain"]),
    ]
)
