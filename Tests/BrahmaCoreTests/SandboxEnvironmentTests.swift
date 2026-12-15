import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan P Task 1: the agents' private temp root is a seam; the engine's default stays `/private/tmp/b-<uid>`.
@Suite(.scratch) struct SandboxEnvironmentTests {
    @Test func claudeTmpRootDefaultUnchanged() {
        #expect(SandboxEnvironment.defaultClaudeTmpRoot.path == "/private/tmp/b-\(getuid())")
        #expect(SandboxEnvironment.current.claudeTmpRoot?.path == "/private/tmp/b-\(getuid())")
        let mine = URL(fileURLWithPath: "/private/tmp/b-test-\(getpid())")
        let env = SandboxEnvironment.current(claudeTmpRoot: mine)
        #expect(env.claudeTmpRoot == mine)
        #expect(env.userHome == SandboxEnvironment.current.userHome && env.shell == SandboxEnvironment.current.shell)
        #expect(env.darwinUserTemp == SandboxEnvironment.current.darwinUserTemp)
    }
}
