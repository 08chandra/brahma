import Foundation
import Testing
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan O: runs the built `brahma` binary against a throwaway data home (the file owner-key and secret stores, never the
/// Keychain). `stdin` is fed to the process; `cwd` is its working directory.
func planOBrahma(_ args: [String], home: URL, env: [String: String] = [:], stdin: String? = nil, cwd: URL? = nil,
                 removing: [String] = []) throws -> (status: Int32, stdout: String, stderr: String) {
    let url = brahmaExecutableURL()
    try #require(FileManager.default.isExecutableFile(atPath: url.path), "build the brahma product first")
    let p = Process()
    p.executableURL = url
    p.arguments = args
    var e = cliEnvironment(home: home)
    e.merge(env) { _, new in new }
    for name in removing { e[name] = nil }
    p.environment = e
    if let cwd { p.currentDirectoryURL = cwd }
    let out = Pipe(), err = Pipe()
    p.standardOutput = out; p.standardError = err
    if let stdin {
        let input = Pipe()
        p.standardInput = input
        try p.run()
        input.fileHandleForWriting.write(Data(stdin.utf8))
        try? input.fileHandleForWriting.close()
    } else {
        p.standardInput = FileHandle.nullDevice
        try p.run()
    }
    let o = out.fileHandleForReading.readDataToEndOfFile(), r = err.fileHandleForReading.readDataToEndOfFile()
    TestReap.wait(p, limit: TestReap.runLimit)
    return (p.terminationStatus, String(decoding: o, as: UTF8.self), String(decoding: r, as: UTF8.self))
}

/// The repository root (for source scans and checked-in fixtures).
func planORepoRoot() -> URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
}

/// `text` with `//` line comments and `/* */` block comments blanked (string literals kept): what a forbidden-name lint reads.
func planOCommentBlanked(_ text: String) -> String {
    var out = ""
    var i = text.startIndex
    var inString = false
    while i < text.endIndex {
        let c = text[i]
        let next = text.index(after: i) < text.endIndex ? text[text.index(after: i)] : nil
        if inString {
            out.append(c)
            if c == "\\", let n = next { out.append(n); i = text.index(i, offsetBy: 2); continue }
            if c == "\"" { inString = false }
            i = text.index(after: i); continue
        }
        if c == "\"" { inString = true; out.append(c); i = text.index(after: i); continue }
        if c == "/", next == "/" {
            while i < text.endIndex, text[i] != "\n" { out.append(" "); i = text.index(after: i) }
            continue
        }
        if c == "/", next == "*" {
            while i < text.endIndex {
                if text[i] == "*", text.index(after: i) < text.endIndex, text[text.index(after: i)] == "/" {
                    out += "  "; i = text.index(i, offsetBy: 2); break
                }
                out.append(text[i] == "\n" ? "\n" : " "); i = text.index(after: i)
            }
            continue
        }
        out.append(c); i = text.index(after: i)
    }
    return out
}
