import Foundation
import Observation
import BrahmaCore

/// Plan O Task O10 (spec §6.4.3, E7): the Export replay sheet's model. It builds the export in memory
/// (`ReplayExport.build`, `ReplayHTML.render`, the second gate `finalCheck`), keeps the exact bytes the preview shows, and saves
/// those same bytes (compared by SHA-256) through the core write path. A refusal is shown and nothing is written. Owner only:
/// without the app's principal nothing is built or saved.
@MainActor @Observable
public final class ExportModel {
    let subject: ReplayExport.Subject
    public var includeComments = false
    public var keepURL = false
    /// The bytes the preview draws and the save writes; nil while building or after a refusal.
    public private(set) var html: Data?
    public private(set) var counts = ScrubCounts()
    public private(set) var lineCount = 0
    /// Raw engine or refusal text; drawn only as `shownRefusal`.
    private(set) var refusal: String?
    /// The file last saved (its name only is drawn).
    private(set) var savedName: String?
    public private(set) var isBuilding = false

    @ObservationIgnored let store: Store
    @ObservationIgnored let paths: BrahmaPaths
    @ObservationIgnored let companyId: String?
    @ObservationIgnored let owner: OwnerPrincipal?
    @ObservationIgnored let gate: DisplayGate
    /// Final review half B: the vault every company's stored values are read from for each build (the CLI's rule).
    @ObservationIgnored let vault: (any SecretVault)?
    @ObservationIgnored var subjectText = ""
    /// Fix round: each rebuild takes the next number; a build that finishes after a newer one started is dropped.
    @ObservationIgnored var generation = 0

    init(subject: ReplayExport.Subject, store: Store, paths: BrahmaPaths, companyId: String?, owner: OwnerPrincipal?, gate: DisplayGate,
         vault: (any SecretVault)?) {
        self.subject = subject; self.store = store; self.paths = paths; self.companyId = companyId; self.owner = owner; self.gate = gate
        self.vault = vault
    }

    public static let ownerRefusal = OwnerPrincipal.refusal
    /// Engine words, drawn as they are (`shownRefusal`): the reason shows exactly when the values can't be read.
    public nonisolated static let unreadRefusalShown: Shown =
        .engine("a stored secret can't be read, so the export can't be checked; nothing was built. Load secrets, then try again.")
    nonisolated static var unreadRefusal: String { unreadRefusalShown.text }
    public nonisolated static let notBuiltRefusal = "Not saved: the preview isn't ready yet; nothing was written."

    /// Builds (again) with the current toggles.
    public func rebuild() async {
        generation += 1
        let mine = generation
        html = nil
        refusal = nil
        guard owner != nil, let companyId else { refusal = Self.ownerRefusal; return }
        isBuilding = true
        defer { if mine == generation { isBuilding = false } }
        // Review minor 5: the vault's non-interactive reads (never a Keychain prompt), like every other leaving path.
        let store = self.store, paths = self.paths, exported = subject, vault = self.vault?.nonInteractive()
        let options = ReplayExport.Options(includeComments: includeComments, keepURL: keepURL)
        let result: Result<(Data, ReplayDocument), ExportRefusal> = await Task.detached {
            // Final review half B: every company's stored values, read now (the CLI's rule); one that can't be read → refused
            // (nothing is built without them).
            guard let textGate = DisplayGateReader.allCompaniesStrict(store: store, vault: vault)?.textGate else {
                return .failure(ExportRefusal(Self.unreadRefusal))
            }
            do {
                var workspaces = [paths.workspaces.path]
                workspaces += try store.companies().map(\.workspacePath)
                let ctx = ScrubContext(gate: textGate, dataHome: paths.home.path, workspaces: workspaces, home: NSHomeDirectory(),
                                       ownerNames: ScrubContext.ownerNames(home: NSHomeDirectory(), workspaces: workspaces), keepHosts: [],
                                       machineNames: ScrubContext.localMachineNames())
                let doc = try ReplayExport.build(store: store, companyId: companyId, subject: exported, options: options, ctx: ctx)
                switch ReplayExport.finalCheck(ReplayHTML.render(doc, tz: store.ownerTimeZone()), gate: textGate) {
                case .success(let data): return .success((data, doc))
                case .failure(let refusal): return .failure(refusal)
                }
            } catch let e as ExportRefusal {
                return .failure(e)
            } catch let e as WorkError {
                return .failure(ExportRefusal(e.message))
            } catch {
                return .failure(ExportRefusal("the export couldn't be built (\(error))"))
            }
        }.value
        guard mine == generation else { return }   // a newer rebuild owns the sheet now
        switch result {
        case .success(let (data, doc)):
            html = data
            counts = doc.counts
            lineCount = doc.lines.count
            subjectText = doc.manifest.subject
        case .failure(let r):
            refusal = r.message
            counts = ScrubCounts()
            lineCount = 0
        }
    }

    /// Saves exactly `html` (the previewed buffer) to `url`. False with `refusal` set when anything refuses: every refusal
    /// reads `Not saved: …`, and the last save's `Saved …` line is cleared first, so the two never show together.
    ///
    /// The save panel asks to Replace a name that exists; Brahma never replaces a file (the core write is exclusive), so a
    /// name that exists is refused here in those words before the write is tried (the write still refuses it on its own).
    @discardableResult
    public func save(to url: URL) async -> Bool {
        savedName = nil
        guard let owner, let companyId else { refusal = Self.ownerRefusal; return false }
        guard let data = html, !isBuilding else {
            // A build that was refused keeps its own reason; otherwise the preview isn't there yet.
            if refusal == nil || isBuilding { refusal = Self.notBuiltRefusal }
            return false
        }
        refusal = nil
        var st = stat()
        if lstat(url.path, &st) == 0 {
            refusal = Self.existsRefusal(url.lastPathComponent)
            return false
        }
        let sha = SHA256.hex(data)
        let store = self.store, paths = self.paths, subject = subjectText, counts = self.counts
        do {
            let written = try await Task.detached {
                try store.writeReplayExport(data, expectedSHA256: sha, to: url, companyId: companyId, subject: subject, counts: counts,
                                            paths: paths, owner: owner)
            }.value
            savedName = written.lastPathComponent
            return true
        } catch let e as ExportRefusal {
            refusal = Self.notSaved(e.message)
        } catch let e as WorkError {
            refusal = Self.notSaved(e.message)
        } catch {
            refusal = Self.notSaved("the file couldn't be saved (\(error.localizedDescription))")
        }
        return false
    }

    /// `Not saved: <reason>.` (the reason's first letter as written; one final period).
    nonisolated static func notSaved(_ reason: String) -> String {
        let trimmed = reason.hasSuffix(".") ? String(reason.dropLast()) : reason
        return "Not saved: " + trimmed + "."
    }

    nonisolated static func existsRefusal(_ name: String) -> String {
        "Not saved: \(name) already exists, and Brahma never replaces a file, even after Replace. Choose another name."
    }

    // MARK: Drawn

    /// What is exported: the item's key (gated), or the week's first day.
    public var shownSubject: (label: Shown, value: Shown) {
        switch subject {
        case .items(let keys): (.engine("ITEM"), gate.line(keys.joined(separator: ", "), max: 40))
        case .week(let start): (.engine("WEEK"), gate.line("from \(Replay.dayString(start, tz: store.ownerTimeZone()))", max: 40))
        }
    }

    /// The name the save panel suggests (gated: it holds the item's key).
    public var suggestedFileName: Shown {
        switch subject {
        case .items(let keys): gate.line("replay-\(keys.joined(separator: "-")).html", max: 80)
        case .week(let start): gate.line("replay-week-\(Replay.dayString(start, tz: store.ownerTimeZone())).html", max: 80)
        }
    }

    /// The refusal, gated (it may name an item key).
    public var shownRefusal: Shown? {
        refusal.map { $0 == Self.unreadRefusal ? Self.unreadRefusalShown : gate.line($0, max: 400) }
    }
    /// The manifest counts as engine text (spec §6.4.3: drawn as `Shown.engine`).
    public var shownCounts: [(label: Shown, count: Shown)] {
        counts.rows.map { (Shown.engine(Self.label($0.rule)), Shown.engine("\($0.count)")) }
    }
    public var shownSummary: Shown {
        let bytes = html.map(\.count) ?? 0
        return Shown.engine("\(lineCount) lines · \(bytes) bytes")
    }
    public var shownSavedName: Shown? { savedName.map { gate.line("Saved " + $0, max: 200) } }

    /// The rows' labels as static engine literals.
    static func label(_ rule: String) -> StaticString {
        switch rule {
        case "external text omitted": "external text omitted"
        case "stored values withheld": "stored values withheld"
        case "paths": "paths"
        case "emails": "emails"
        case "phone numbers": "phone numbers"
        case "IP addresses": "IP addresses"
        case "MAC addresses": "MAC addresses"
        case "URLs": "URLs"
        case "host names": "host names"
        case "owner names": "owner names"
        case "hidden characters": "hidden characters"
        default: "other"
        }
    }
}

extension AppModel {
    /// The Export replay sheet's model for `itemKey` in the selected company, with the company's gate refreshed now.
    public func makeExportModel(itemKey: String) async -> ExportModel {
        await makeExportModel(.items([itemKey]))
    }

    /// The same sheet for this week: the week the Shipped tile counts, fixed when the sheet opens.
    public func makeWeekExportModel() async -> ExportModel {
        await makeExportModel(.week(DigestBuilder.weekStart(now: Store.now(), tz: ownerTimeZone)))
    }

    private func makeExportModel(_ subject: ReplayExport.Subject) async -> ExportModel {
        let gate = await freshDisplayGate(for: selectedCompanyId)
        return ExportModel(subject: subject, store: store, paths: paths, companyId: selectedCompanyId, owner: owner, gate: gate,
                           vault: secretVault)
    }
}
