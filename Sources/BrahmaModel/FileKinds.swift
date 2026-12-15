import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
import BrahmaSafety
import BrahmaFoundation
#endif

// Plan S Task S11: `ArtifactKind`, `ArtifactSniffer` and `ArtifactPolicy` moved to `BrahmaSafety/Artifacts/ArtifactKinds.swift`
// (the helper's `stageCopy` applies them); BrahmaCore re-exports the kernel.

// Plan S Task S12: `ArchiveStats`, `ArchiveError` and `ArchiveRatio` moved to `BrahmaSafety/Archive/ZipArchive.swift` (the
// helper's `extractText` reads the central directory itself); BrahmaCore re-exports the kernel.
