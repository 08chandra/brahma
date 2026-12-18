import Foundation
import Testing
import GRDB
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation

/// Plan O Task O9 (spec §6.4.3, §8): `brahma replay-export`, run as the CLI. Each refusal is pinned before the success leg.
@Suite(.scratch, .processTier) struct ReplayExportCommandTests {
    struct Home {
        let owner: OwnerTestHome
        let key: String
        var paths: BrahmaPaths { ownerPaths(owner.url) }
        /// A folder outside the data home and the workspaces.
        var outDir: URL { owner.url.appending(path: "exports") }

        static func make() throws -> Home {
            let owner = try OwnerTestHome()
            let made = try planOBrahma(["company", "create", "Acme", "--goal", "g", "--agents", "0"], home: owner.url)
            try #require(made.status == 0, "\(made.stderr)")
            let added = try planOBrahma(["items", "add", "Acme", "--type", "task", "--title", "Streak counter"], home: owner.url)
            try #require(added.status == 0, "\(added.stderr)")
            let store = try Store(path: ownerPaths(owner.url).database.path, migrations: .apply)
            let company = try #require(try store.companies().first)
            let key = try #require(try store.workItems(companyId: company.id).first?.key)
            let h = Home(owner: owner, key: key)
            try FileManager.default.createDirectory(at: h.outDir, withIntermediateDirectories: true)
            return h
        }

        func run(_ extra: [String], env: [String: String] = [:]) throws -> (status: Int32, stdout: String, stderr: String) {
            try planOBrahma(["replay-export", "Acme", "--item", key] + extra, home: owner.url, env: env)
        }

        func exports() throws -> [Row] {
            let store = try Store(path: paths.database.path, migrations: .apply)
            return try store.writer.read { db in try Row.fetchAll(db, sql: "SELECT * FROM replayExport") }
        }
    }

    @Test func ownerShellRequired() throws {
        let h = try Home.make()
        let out = h.outDir.appending(path: "r.html").path
        let r = try h.run(["--out", out, "--yes"], env: ["BRAHMA_AGENT_ID": "a1"])
        #expect(r.status != 0)
        #expect(!FileManager.default.fileExists(atPath: out))
    }

    @Test func nonTTYWithoutYesRefuses() throws {
        let h = try Home.make()
        let out = h.outDir.appending(path: "r.html").path
        let r = try h.run(["--out", out])
        #expect(r.status != 0)
        #expect(r.stderr.contains("not a terminal: pass --yes"), "\(r.stderr)")
        #expect(!FileManager.default.fileExists(atPath: out))
        #expect(try h.exports().isEmpty)
    }

    @Test func refusedTargets() throws {
        let h = try Home.make()
        // Inside the data home, inside the workspaces root.
        for dir in [h.paths.home, h.paths.workspaces] {
            let r = try h.run(["--out", dir.appending(path: "r.html").path, "--yes"])
            #expect(r.status != 0, "\(dir.path)")
        }
        // An existing target (O_EXCL: never replaced).
        let existing = h.outDir.appending(path: "taken.html")
        try Data("mine".utf8).write(to: existing)
        let taken = try h.run(["--out", existing.path, "--yes"])
        #expect(taken.status != 0)
        #expect(try Data(contentsOf: existing) == Data("mine".utf8))
        // A symlinked parent.
        let link = h.owner.url.appending(path: "link-to-exports")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: h.outDir)
        let linked = try h.run(["--out", link.appending(path: "r.html").path, "--yes"])
        #expect(linked.status != 0)
        #expect(linked.stderr.contains("symbolic link"), "\(linked.stderr)")
        #expect(!FileManager.default.fileExists(atPath: h.outDir.appending(path: "r.html").path))
        #expect(try h.exports().isEmpty)
    }

    /// Fix round: a company workspace outside the workspaces root is refused too.
    @Test func companyWorkspaceOutsideTheRootRefused() throws {
        let h = try Home.make()
        let elsewhere = h.owner.url.appending(path: "elsewhere-ws")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let store = try Store(path: h.paths.database.path, migrations: .apply)
        try store.writer.write { db in try db.execute(sql: "UPDATE company SET workspacePath = ?", arguments: [elsewhere.path]) }
        let r = try h.run(["--out", elsewhere.appending(path: "r.html").path, "--yes"])
        #expect(r.status != 0)
        #expect(!FileManager.default.fileExists(atPath: elsewhere.appending(path: "r.html").path))
        #expect(try h.exports().isEmpty)
    }

    /// Gate fix (minor): the prompt is reached (a pseudo-terminal on stdin, through `script`), and with --json it goes to
    /// stderr: stdout (the terminal) carries only the JSON. Without a terminal the export is refused before any prompt.
    @Test func jsonPromptGoesToStderr() throws {
        let h = try Home.make()
        let refused = try h.run(["--out", h.outDir.appending(path: "r0.html").path, "--json"])
        #expect(refused.status != 0)
        #expect(refused.stdout.isEmpty, "\(refused.stdout)")
        for (answer, writes) in [("n", false), ("y", true)] {
            let out = h.outDir.appending(path: "r-\(answer).html")
            let errFile = h.owner.url.appending(path: "prompt-\(answer).err")
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/script")
            // `script` gives the command a terminal for stdin and stdout; its stderr goes to a file.
            p.arguments = ["-q", "/dev/null", "/bin/sh", "-c", #"exec "$0" "$@" 2>"$ERR_FILE""#, brahmaExecutableURL().path,
                           "replay-export", "Acme", "--item", h.key, "--out", out.path, "--json"]
            var env = cliEnvironment(home: h.owner.url)
            env["ERR_FILE"] = errFile.path
            p.environment = env
            let input = Pipe(), output = Pipe()
            p.standardInput = input
            p.standardOutput = output
            p.standardError = FileHandle.nullDevice
            try p.run()
            input.fileHandleForWriting.write(Data("\(answer)\n".utf8))
            let terminal = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            TestReap.wait(p, limit: TestReap.runLimit)
            try? input.fileHandleForWriting.close()
            let stderr = (try? String(contentsOf: errFile, encoding: .utf8)) ?? ""
            #expect(stderr.contains("write \(out.path)? [y/N]"), "\(answer): \(stderr)")
            #expect(!terminal.contains("[y/N]"), "\(answer): \(terminal)")
            #expect(FileManager.default.fileExists(atPath: out.path) == writes, "\(answer)")
            if writes {
                #expect(p.terminationStatus == 0, "\(stderr)")
                #expect(terminal.contains("\"sha256\""), "\(terminal)")
            } else {
                #expect(p.terminationStatus != 0)
                #expect(stderr.contains("nothing was written"), "\(stderr)")
            }
        }
    }

    @Test func writtenBytesAreThePreviewBuffer() throws {
        let h = try Home.make()
        let out = h.outDir.appending(path: "replay.html")
        // The dev hook overwrites the preview file after it was written: the export still holds the previewed buffer.
        let r = try h.run(["--out", out.path, "--yes"], env: ["BRAHMA_DEV": "1", "BRAHMA_REPLAY_PREVIEW_SWAP": "1"])
        #expect(r.status == 0, "\(r.stderr)")
        let written = try Data(contentsOf: out)
        let sha = SHA256.hex(written)
        #expect(r.stdout.contains("wrote \(out.lastPathComponent)") || r.stdout.contains("(sha256 \(sha))"), "\(r.stdout)")
        #expect(r.stdout.contains("(sha256 \(sha))"))
        #expect(String(decoding: written, as: UTF8.self).hasPrefix("<!DOCTYPE html>"))
        // The preview: in the data home's tmp, 0600, and it is what the hook left (never read back).
        let tmp = h.paths.home.appending(path: "tmp")
        let previews = try FileManager.default.contentsOfDirectory(atPath: tmp.path).filter { $0.hasPrefix("replay-export-") }
        #expect(previews.count == 1)
        let preview = tmp.appending(path: try #require(previews.first))
        let mode = try #require(try FileManager.default.attributesOfItem(atPath: preview.path)[.posixPermissions] as? Int)
        #expect(mode & 0o777 == 0o600)
        #expect(try Data(contentsOf: preview) == Data("swapped".utf8))
        // The audit row: the SHA-256, the subject, no path.
        let rows = try h.exports()
        #expect(rows.count == 1)
        #expect(rows.first?["sha256"] as String? == sha)
        #expect(rows.first?["subject"] as String? == "items:\(h.key)")
        var all = ""
        if let row = rows.first {
            for name in row.columnNames {
                let v: DatabaseValue = row[name]
                all += v.description + " "
            }
        }
        #expect(!all.contains(h.owner.url.path) && !all.contains("replay.html"))
    }
}
