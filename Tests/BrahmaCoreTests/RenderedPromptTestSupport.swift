import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan S Task S13: tests read a turn's typed prompt (`RenderedPrompt`) as its text. Test-only conveniences; production code
/// reads `.text` explicitly.
extension RenderedPrompt {
    func contains(_ s: some StringProtocol) -> Bool { text.contains(s) }
    func hasPrefix(_ s: String) -> Bool { text.hasPrefix(s) }
    func hasSuffix(_ s: String) -> Bool { text.hasSuffix(s) }
    func range(of s: String) -> Range<String.Index>? { text.range(of: s) }
    func split(separator: Character) -> [Substring] { text.split(separator: separator) }
    func components(separatedBy s: String) -> [String] { text.components(separatedBy: s) }
    var utf8: String.UTF8View { text.utf8 }
    var count: Int { text.count }

    static func == (a: RenderedPrompt, b: String) -> Bool { a.text == b }
}

extension PromptBuilder {
    /// A test's one-line prompt text, as one field (newlines would be flattened; the tests' prompts have none).
    static func plain(_ s: String) -> RenderedPrompt {
        var b = PromptBuilder()
        b.field("", Untrusted(s, from: .owner, taint: .clean), max: 1 << 20, whenTainted: .frame, style: FieldStyle(trim: false))
        return b.build()
    }
}

extension TurnRequest {
    /// A request whose prompts are a test's own one-line texts (`"P"`, `"ROLE"`, a live probe's instruction).
    init(agent: Agent, company: Company, prompt: String, appendSystemPrompt: String?, mcpConfigPath: String,
         workingDirectory: String, profile: PermissionProfile, addDirs: [String] = [], environment: [String: String] = [:]) {
        self.init(agent: agent, company: company, prompt: PromptBuilder.plain(prompt),
                  appendSystemPrompt: appendSystemPrompt.map(PromptBuilder.plain), mcpConfigPath: mcpConfigPath,
                  workingDirectory: workingDirectory, profile: profile, addDirs: addDirs, environment: environment)
    }
}
