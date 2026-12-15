import ArgumentParser
import Foundation
import BrahmaCore

/// `brahma replay-export <company> (--item KEY… | --week yyyy-MM-dd) --out FILE [--json] [--include-comments] [--keep-url]
/// [--yes]` (Plan O Task O9, spec §6.4, §8): a redacted, self-contained HTML replay. The bytes are built and checked whole in
/// memory, a preview copy goes to `<data home>/tmp` (0600), the manifest counts are printed, and the file is written only
/// with `--yes` or an interactive `y`. What is written is the in-memory buffer that was previewed (compared by SHA-256); the
/// preview file is never read back. Owner only.
struct ReplayExportCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "replay-export",
        abstract: "Export a redacted, shareable replay of items or a week as one HTML file (owner only).",
        discussion: "Stored secrets, paths, personal data, URLs and external text are removed; tool calls, transcripts, memory, "
            + "resources and handbook text are never included. A preview is written to the data home's tmp folder first; the file "
            + "is written only with --yes or after you answer y. A non-interactive run needs --yes. The preview (already "
            + "redacted) stays at the printed path; delete it when you are done.")

    @Argument(help: "The company (name or slug).") var company: String
    @Option(name: .customLong("item"), help: "An item key (repeat for more, at most \(ReplayExport.maxItems)).") var items: [String] = []
    @Option(help: "The week starting on this day, yyyy-MM-dd in your time zone.") var week: String?
    @Option(help: "The file to write (it must not exist; outside every workspace and the data home).") var out: String
    @Flag(help: "Print the manifest and the result as JSON.") var json = false
    @Flag(name: .customLong("include-comments"), help: "Include item comments (each scrubbed and taint-checked).") var includeComments = false
    @Flag(name: .customLong("keep-url"), help: "Keep the production host of the week's releases.") var keepURL = false
    @Flag(help: "Write without asking.") var yes = false

    func run() throws {
        let owner = try requireOwnerShell()
        let (store, paths) = try openStore()
        let c = try resolveCompany(store, company)
        let tz = store.ownerTimeZone()
        let subject: ReplayExport.Subject
        switch (items.isEmpty, week) {
        case (false, nil): subject = .items(items.map { $0.uppercased() })
        case (true, let day?):
            guard let range = Replay.dayInterval(day, tz: tz) else { throw fail("--week wants a date as yyyy-MM-dd") }
            subject = .week(range.start)
        default: throw fail("name --item KEY (one or more) or --week yyyy-MM-dd")
        }
        guard let known = CLITextGate.of(store).known else {
            throw fail("your stored secrets can't be read, so the export can't be checked; run `brahma secret load` in Terminal, then try again")
        }
        let gate = GlobalSearch.TextGate(knownValues: known)
        var workspaces = [paths.workspaces.path]
        workspaces += try store.companies().map(\.workspacePath)
        let ownerNames = ScrubContext.ownerNames(home: NSHomeDirectory(), workspaces: workspaces)
        let ctx = ScrubContext(gate: gate, dataHome: paths.home.path, workspaces: workspaces, home: NSHomeDirectory(),
                               ownerNames: ownerNames, keepHosts: [], machineNames: ScrubContext.localMachineNames())
        let doc: ReplayDocument
        do {
            doc = try ReplayExport.build(store: store, companyId: c.id, subject: subject,
                                         options: .init(includeComments: includeComments, keepURL: keepURL), ctx: ctx)
        } catch let e as ExportRefusal { throw fail(text: e.message) } catch let e as WorkError { throw fail(text: e.message) }
        let html: Data
        switch ReplayExport.finalCheck(ReplayHTML.render(doc, tz: tz), gate: gate) {
        case .failure(let refusal): throw fail(text: refusal.message)
        case .success(let data): html = data
        }
        let sha = SHA256.hex(html)
        let preview: URL
        do { preview = try Store.writeReplayPreview(html, paths: paths) } catch let e as ExportRefusal { throw fail(text: e.message) }
        // A dev-only test hook: the preview file is overwritten after it was written; the written file must not change.
        let env = ProcessInfo.processInfo.environment
        if env["BRAHMA_DEV"] == "1", env["BRAHMA_REPLAY_PREVIEW_SWAP"] == "1" {
            _ = try EngineFiles.removeNoFollow(preview, under: paths.home)
            _ = try EngineFiles.createNoFollow(Data("swapped".utf8), under: paths.home, "tmp/" + preview.lastPathComponent)
        }
        if !json {
            print("replay export \(doc.manifest.subject): \(doc.lines.count) lines")
            for row in doc.counts.rows where row.count > 0 { print("  \(row.rule): \(row.count)") }
            print("preview: \(preview.path)")
        }
        if !yes {
            guard isatty(STDIN_FILENO) == 1 else { throw fail("not a terminal: pass --yes to write \(out)") }
            let prompt = "write \(out)? [y/N] "
            // With --json, stdout carries only the JSON; the question goes to stderr.
            if json { FileHandle.standardError.write(Data(prompt.utf8)) } else { print(prompt, terminator: "") }
            guard readLine()?.trimmingCharacters(in: .whitespaces).lowercased() == "y" else { throw fail("nothing was written") }
        }
        // A relative path is the shell's working directory's (Foundation resolves it).
        let target = URL(fileURLWithPath: out).standardizedFileURL
        let written: URL
        do {
            written = try store.writeReplayExport(html, expectedSHA256: sha, to: target, companyId: c.id, subject: doc.manifest.subject,
                                                  counts: doc.counts, paths: paths, owner: owner)
        } catch let e as ExportRefusal { throw fail(text: e.message) } catch let e as WorkError { throw fail(text: e.message) }
        if json {
            struct Out: Encodable { var manifest: ReplayManifest; var sha256: String; var wrote: String }
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys]
            enc.dateEncodingStrategy = .iso8601
            print(String(decoding: try enc.encode(Out(manifest: doc.manifest, sha256: sha, wrote: written.path)), as: UTF8.self))
        } else {
            print("wrote \(written.path) (sha256 \(sha))")
        }
    }
}
