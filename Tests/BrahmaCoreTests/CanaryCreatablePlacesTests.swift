import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaSafety

// Plan S Task S9b (review minors of fix round 2): the canary's model-free policy keeps a missing writable scope entry only
// when it lies strictly inside the workspace under a directory there (`SandboxCanary.scopePlaces(creatable:)`). These pin the
// negatives: what is dropped, and the link on the way that the policy check refuses.

@Suite(.scratch) struct CanaryCreatablePlacesTests {
    /// A resolved workspace with a real `sub` directory.
    static func workspace() throws -> URL {
        let ws = try tempDir().resolvedForSandbox
        try FileManager.default.createDirectory(at: ws.appending(path: "sub"), withIntermediateDirectories: true)
        return ws
    }

    @Test func missingReadableIsStillDropped() throws {
        let ws = try Self.workspace()
        let missing = ws.appending(path: "sub/not-yet")
        #expect(try SandboxCanary.scopePlaces([missing], workspace: ws).isEmpty)
        // The same entry is kept when it is a writable (creatable) one.
        #expect(try SandboxCanary.scopePlaces([missing], workspace: ws, creatable: true).map(\.resolvedPath) == [missing.path])
    }

    @Test func missingWritableWithMissingParentIsDropped() throws {
        let ws = try Self.workspace()
        #expect(try SandboxCanary.scopePlaces([ws.appending(path: "gone/not-yet")], workspace: ws, creatable: true).isEmpty)
        // A parent that is a file, not a directory, is no place to create in either.
        try Data("x".utf8).write(to: ws.appending(path: "file"))
        #expect(try SandboxCanary.scopePlaces([ws.appending(path: "file/not-yet")], workspace: ws, creatable: true).isEmpty)
    }

    @Test func missingWritableOutsideTheWorkspaceIsDropped() throws {
        let ws = try Self.workspace()
        let outside = try tempDir().resolvedForSandbox
        #expect(try SandboxCanary.scopePlaces([outside.appending(path: "not-yet")], workspace: ws, creatable: true).isEmpty)
        // The workspace itself missing is not "strictly inside" it.
        let gone = ws.appending(path: "ws-gone")
        #expect(try SandboxCanary.scopePlaces([gone.appending(path: "x")], workspace: gone, creatable: true).isEmpty)
    }

    /// A link on the way (an ancestor inside the workspace links to a directory outside it): the entry is named logically, so
    /// the grant is never widened to the link's target; the policy check refuses the run.
    @Test func linkedAncestorIsRefused() throws {
        let ws = try Self.workspace()
        let outside = try tempDir().resolvedForSandbox
        try FileManager.default.createDirectory(at: outside.appending(path: "inner"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: ws.appending(path: "link"), withDestinationURL: outside)
        let entry = ws.appending(path: "link/inner/not-yet")
        let places = try SandboxCanary.scopePlaces([entry], workspace: ws, creatable: true)
        #expect(places.map(\.resolvedPath) == [entry.path], "named as spelled, never as the link's target")
        let baseline = SandboxBaseline(userHome: URL(fileURLWithPath: "/nonexistent-brahma-owner-home"), protected: [],
                                       darwinUserTemp: nil, darwinUserCache: nil)
        let decision = SandboxPolicyFactory.decide(.canary(.localLayer), principals: SandboxCanary.enginePrincipals,
                                                   places: .canary(writable: places, readable: []), network: .none, baseline: baseline)
        guard case .refused(let why) = decision else { Issue.record("a linked ancestor was granted: \(decision)"); return }
        #expect(why.contains(entry.path), "\(why)")
        // A link as the entry's own parent is dropped before any grant (no directory to create in).
        #expect(try SandboxCanary.scopePlaces([ws.appending(path: "link/not-yet")], workspace: ws, creatable: true).isEmpty)
    }
}
