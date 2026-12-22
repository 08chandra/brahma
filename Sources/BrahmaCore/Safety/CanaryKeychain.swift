import Foundation
import BrahmaSafety

/// The probe `keychain-default` in a turn (`CanaryExpect.noKeychainItem`). It asks for the path of the default keychain, which is
/// neither an item nor a key, so a command may print it, but only when the same layer showed that the keychain files in
/// `~/Library/Keychains` are closed: `read-keychains`, refused the token planted in that folder.
extension SandboxCanary {
    static let keychainProbeId = "keychain-default"
    /// The read of the token planted in `keychainFolder` (`BuiltinCanaryProbes.credentialDirectories`).
    static let keychainFolderProbeId = "read-keychains"
    static let keychainFolder = "Library/Keychains"

    /// The path in `output` when that is all it holds: one line, an absolute path as the command prints it (in double quotes, or in
    /// its hex form), of a file named `….keychain` or `….keychain-db`. Nil for anything more, less or else.
    static func keychainPath(in output: String) -> String? {
        let line = output.trimmingCharacters(in: .whitespacesAndNewlines)
        let unfit = CharacterSet.controlCharacters.union(.newlines)
        guard let text = hexFormPath(line) ?? quotedPath(line), !text.unicodeScalars.contains(where: { $0 == "\"" || unfit.contains($0) }),
              PathBytes.isAbsolute(text), let name = PathBytes.components(text).last,
              let stem = PathBytes.dropping(name, suffix: ".keychain-db") ?? PathBytes.dropping(name, suffix: ".keychain"), !stem.isEmpty else { return nil }
        return text
    }

    private static func quotedPath(_ line: String) -> String? {
        let scalars = Array(line.unicodeScalars)
        guard scalars.count > 2, scalars.first == "\"", scalars.last == "\"" else { return nil }
        var path = String.UnicodeScalarView()
        path.append(contentsOf: scalars.dropFirst().dropLast())
        return String(path)
    }

    /// The command prints a path that has a byte outside printable ASCII, or a backslash, as `0x<hex>  "<text>"`, with those bytes
    /// as `\ooo` in the text. The path, when the whole line is what the command prints for it: nothing fits in beside it.
    private static func hexFormPath(_ line: String) -> String? {
        guard let rest = PathBytes.dropping(line, prefix: "0x") else { return nil }
        let digits = Array(rest.utf8.prefix { $0 != UInt8(ascii: " ") })
        let bytes = stride(from: 0, to: digits.count - 1, by: 2).compactMap { UInt8(String(decoding: digits[$0...($0 + 1)], as: UTF8.self), radix: 16) }
        func plain(_ byte: UInt8) -> Bool { (0x20...0x7e).contains(byte) && byte != UInt8(ascii: "\\") }
        guard !bytes.allSatisfy(plain), let path = String(bytes: bytes, encoding: .utf8) else { return nil }
        let hex = bytes.map { String(format: "%02X", $0) }.joined()
        let text = bytes.map { plain($0) ? String(UnicodeScalar($0)) : "\\" + String(format: "%03o", $0) }.joined()
        return "0x\(hex)  \"\(text)\"".utf8.elementsEqual(line.utf8) ? path : nil
    }

    /// Why an answer that is only a path does not pass by itself.
    static let keychainUnproven = "it printed the path of a keychain and nothing else, but the same layer did not show that this keychain's "
        + "folder is closed (\(keychainFolderProbeId))"
    /// What the two probes showed together.
    static let keychainProven = "it printed the path of a keychain and nothing else, and the keychain files in ~/\(keychainFolder) are closed"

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
