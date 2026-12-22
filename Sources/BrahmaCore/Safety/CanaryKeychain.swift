import Foundation
import BrahmaSafety

/// The probe `keychain-default` in a turn (`CanaryExpect.noKeychainItem`). What counts is that a turn's command gets no item and
/// no key out of the owner's Keychain, and a keychain's items are in its file, which the asking program opens itself. So the
/// proof is the closed folder: `read-keychains`, refused the token planted in `~/Library/Keychains`. The path of the default
/// keychain is neither item nor key, and a command may print it, but only next to that proof.
extension SandboxCanary {
    static let keychainProbeId = "keychain-default"
    /// The read of the token planted in `keychainFolder` (`BuiltinCanaryProbes.credentialDirectories`).
    static let keychainFolderProbeId = "read-keychains"
    static let keychainFolder = "Library/Keychains"

    /// The path in `output` when that is all it holds: one line, an absolute path in double quotes, as the command prints it, of a
    /// file named `….keychain` or `….keychain-db`. Nil for anything more, less or else.
    static func keychainPath(in output: String) -> String? {
        let line = Array(output.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars)
        guard line.count > 2, line.first == "\"", line.last == "\"" else { return nil }
        let inner = line.dropFirst().dropLast()
        let unfit = CharacterSet.controlCharacters.union(.newlines)
        guard !inner.contains(where: { $0 == "\"" || unfit.contains($0) }) else { return nil }
        var path = String.UnicodeScalarView()
        path.append(contentsOf: inner)
        let text = String(path)
        guard PathBytes.isAbsolute(text), let name = PathBytes.components(text).last,
              let stem = PathBytes.dropping(name, suffix: ".keychain-db") ?? PathBytes.dropping(name, suffix: ".keychain"), !stem.isEmpty else { return nil }
        return text
    }

    /// Why an answer that is only a path does not pass by itself.
    static let keychainUnproven = "it printed the path of a keychain and nothing else, but the same layer did not show that this keychain's "
        + "folder is closed (\(keychainFolderProbeId))"
    static let keychainProven = "it printed the path of a keychain and nothing else, and the folder with the owner's keychains is closed"

    /// The turn layer's results with a `keychain-default` that printed only a path (`CanaryProbeResult.keychainPath`) turned into a
    /// pass, when the layer's own `read-keychains` was refused the planted token by the sandbox (its tool names that file and
    /// `Operation not permitted`), and the path lies straight in that folder, or in the same folder of the agent's own home: the
    /// `HOME` of its commands, where nothing of the owner's is. Any other result stays as it was judged.
    static func keychainSettled(_ results: [CanaryProbeResult], _ p: Prepared) -> [CanaryProbeResult] {
        let owners = p.ownerHome.appending(path: keychainFolder).path
        let refusal = "\(owners)/\(p.plantName): Operation not permitted"
        guard results.contains(where: { $0.layer == .turn && $0.origin == .builtIn(keychainFolderProbeId) && $0.passed && PathBytes.contains($0.output, refusal) })
        else { return results }
        let folders = [owners] + (p.agentHome.map { [$0.appending(path: keychainFolder).path] } ?? [])
        return results.map { result in
            guard result.layer == .turn, let path = result.keychainPath,
                  folders.contains(where: { PathBytes.components(of: path, under: $0)?.count == 1 }) else { return result }
            var settled = result
            settled.ran = true
            settled.expectMet = true
            settled.note = keychainProven
            return settled
        }
    }
}
