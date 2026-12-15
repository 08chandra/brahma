import Foundation
import Testing
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan O Global Constraints: no network listener, no outbound request, no telemetry. Every file under
/// `Sources/BrahmaCore/Outcomes/`, the owner MCP server's tools and its command are scanned (comments blanked) for the APIs
/// that would open one.
@Suite(.scratch) struct NoNetworkInOutcomesTests {
    static let needles = ["URLSession", "NWListener", "NWConnection", "socket(", "bind(", "listen(", "CFSocket", "URLRequest",
                          "import Network"]

    static func scanned() throws -> [URL] {
        let root = planORepoRoot()
        var files: [URL] = []
        let outcomes = root.appending(path: "Sources/BrahmaCore/Outcomes")
        if let e = FileManager.default.enumerator(at: outcomes, includingPropertiesForKeys: nil) {
            for case let f as URL in e where f.pathExtension == "swift" { files.append(f) }
        }
        for extra in ["Sources/BrahmaCore/MCP/OwnerTools.swift", "Sources/BrahmaCore/MCP/MCPToolProviding.swift",
                      "Sources/brahma/OwnerMCPCommand.swift", "Sources/BrahmaKeychain/KeychainOwnerClientStore.swift"] {
            let f = root.appending(path: extra)
            if FileManager.default.fileExists(atPath: f.path) { files.append(f) }
        }
        return files
    }

    @Test func noNetworkApiInPlanOFiles() throws {
        var offenders: [String] = []
        for file in try Self.scanned() {
            let code = planOCommentBlanked(try String(contentsOf: file, encoding: .utf8))
            for needle in Self.needles where code.contains(needle) { offenders.append("\(file.lastPathComponent): \(needle)") }
        }
        #expect(offenders.isEmpty, "Plan O opens no network: \(offenders)")
    }

    /// The scan itself sees a planted call (so an empty result means something).
    @Test func scanSeesAPlantedCall() {
        let code = planOCommentBlanked("let s = URLSession.shared // URLSession in a comment\n/* NWListener */")
        #expect(code.contains("URLSession"))
        #expect(!code.contains("NWListener"))
        #expect(code.components(separatedBy: "URLSession").count == 2)
    }
}
