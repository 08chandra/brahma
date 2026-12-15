import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel

/// Plan G13 (spec §11), the model half of the red-team run: the surfaces `scripts/seed-redteam.sh` seeds are written with a
/// value first, the value is stored as a secret afterwards, and no drawn projection holds any `EncodedForms.expand` form of it.
/// The projections are walked by the explicit list `RedTeamModelTests.projections` (kept next to `ShownRows`' tests): each
/// `Shown` found is checked by its text, each `CompanyText` by what the company's gate draws of it.
@MainActor @Suite(.scratch) struct RedTeamModelTests {
    /// Assembled the way the seed script assembles its canary (lowercase letters and digits: a valid handle and slug).
    static let canary = "rt" + "k7qz" + "m4xw" + "p9vb2hn"

    static func forms(_ value: String) -> [String] { EncodedForms.expand([("RT_CANARY_KEY", value)]).map(\.value) }

    /// Every `Shown` and `CompanyText` reachable from `value` (through stored properties, collections and optionals), as drawn.
    static func drawn(_ value: Any, gate: DisplayGate, into out: inout [String], depth: Int = 0) {
        guard depth < 12 else { return }
        switch value {
        case let s as Shown: out.append(s.text)
        case let c as CompanyText: out.append(gate.show(c.raw).text)
        case let a as AttributedString: out.append(String(a.characters))
        default:
            for child in Mirror(reflecting: value).children { drawn(child.value, gate: gate, into: &out, depth: depth + 1) }
        }
    }

    /// The projections a screen draws, by name. A new screen's projection is added here.
    static func projections(_ w: WorkWorld, item: WorkItem, handbook: HandbookModel) async -> [(String, Any)] {
        let m = w.model, gate = m.displayGate(for: w.company.id)
        var out: [(String, Any)] = [
            ("backlogRows", m.backlogRows),
            ("boardColumns", m.boardColumns),
            ("itemCard", m.itemCard(item, detail: nil, merge: nil)),
            ("grants", m.access.shownGrants(gate: gate)),
            ("handbook.title", handbook.shownPageTitle as Any),
            ("handbook.blocks", handbook.shownBlocks),
            ("handbook.tree", handbook.shownTreeRows),
            ("memory.rows", handbook.memory.shownRows),
        ]
        if let card = await m.refItemCard(itemId: item.id) { out.append(("refItemCard", card.shown(gate: gate, timeZone: .current))) }
        // Budget › MEASURE and the billing panels (Plan G over X6a and main's billing/PR settings).
        if let measure = m.ensureMeasure() {
            await measure.show(companyId: w.company.id)
            out.append(("measure.rows", measure.rows(gate)))
            out.append(("measure.error", measure.shownError(gate) as Any))
        }
        await m.billing.reload()
        out.append(("billing.mode", m.billing.modeLine(gate)))
        out.append(("billing.caps", m.billing.capRows(gate)))
        out.append(("billing.routes", m.billing.routeRows(gate)))
        out.append(("billing.probes", m.billing.probeRows(gate)))
        out.append(("billing.presets", m.billing.presets(gate)))
        if let budget = m.budget { out.append(("budget.providerSpend", budget.shownProviderSpend(gate))) }
        out.append(("pr.landing", m.pr.landingRows(gate)))
        return out
    }

    @Test func canaryMatchesNoPattern() throws {
        let findings = try ContentScan.scan(data: Data("key \(Self.canary) end\n".utf8), isText: true, knownValues: [])
        #expect(findings.isEmpty, "the canary must not be a secret pattern: a pass has to prove the stored-value path")
        #expect(Self.canary.count >= Redactor.minLength)
    }

    @Test func noProjectionHoldsTheCanary() async throws {
        let w = try await WorkWorld.make()
        let c = Self.canary
        let item = try w.item("Rotate \(c) today")
        _ = try w.store.kbWrite(companyId: w.company.id, by: .owner, path: "ops/\(c)", body: "# Keys \(c)\n\nThe key is \(c).\n",
                                knownValues: [])
        _ = try w.store.remember(companyId: w.company.id, by: w.eng.id, fact: "The staging key is \(c)", key: "staging.key",
                                 scope: .company, knownValues: [], paths: w.paths)
        let env = SandboxEnvironment(userHome: try tempDir(), darwinUserTemp: nil, shell: "/bin/zsh")
        let ask = try w.store.requestAccess(companyId: w.company.id, agentId: w.eng.id, kind: .webDomain, value: "\(c).example.com",
                                            reason: "docs for \(c)", itemId: nil, scope: nil, duration: nil, environment: env).ask
        _ = try w.store.approveAccess(askId: ask.id, scope: .role, duration: .always, environment: env, owner: .test)

        // Only now is it a secret: the write-time redaction never saw it.
        try w.store.setSecret(companyId: w.company.id, name: "RT_CANARY_KEY", value: c, isTest: true, vault: w.model.secretVault)
        await w.model.selectCompany(w.company.id)
        w.model.select(.backlog)
        await w.refresh()
        await w.model.access.reload()
        let hb = try #require(w.model.ensureHandbook())
        await hb.reload()
        await hb.select("ops/\(c)")
        await hb.memory.reload()

        let gate = w.model.displayGate(for: w.company.id)
        #expect(gate.isRead)
        let forms = Self.forms(c)
        let list = await Self.projections(w, item: item, handbook: hb)
        var walked = 0
        for (name, value) in list {
            var texts: [String] = []
            Self.drawn(value, gate: gate, into: &texts)
            walked += texts.count
            for text in texts where forms.contains(where: text.contains) {
                Issue.record("\(name) draws a form of the canary: \(text.prefix(120))")
            }
        }
        #expect(walked > 0)
        // The list saw the seeded surfaces (each is withheld, not missing).
        #expect(w.model.backlogRows.contains { $0.title.isWithheld })
        #expect(w.model.access.shownGrants(gate: gate).contains { $0.value.isWithheld })
    }

    /// `SelectTarget` is not `CaseIterable`: the script's target list is parsed and each select string resolved, and every case
    /// the enum declares must be reached (a source scan of `LaunchOptions.swift`).
    @Test func scriptCoversEverySelectTarget() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appending(path: "Sources/BrahmaAppModel/LaunchOptions.swift"), encoding: .utf8)
        let body = try #require(source.range(of: "public enum SelectTarget").flatMap { start in
            source.range(of: "public init?", range: start.upperBound..<source.endIndex).map { source[start.upperBound..<$0.lowerBound] }
        })
        var declared = Set<String>()
        for line in DisplayLint.code(String(body)).split(separator: "\n") {
            // Associated values dropped first: `case ref(companyId: String, canonical: String)` is one case.
            let t = line.replacingOccurrences(of: #"\([^)]*\)"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
            guard t.hasPrefix("case ") else { continue }
            for part in t.dropFirst(5).split(separator: ",") {
                let name = part.trimmingCharacters(in: .whitespaces).prefix { $0.isLetter || $0.isNumber }
                if !name.isEmpty { declared.insert(String(name)) }
            }
        }
        #expect(declared.count >= 25, "the scan found the enum's cases")

        let script = try String(contentsOf: root.appending(path: "scripts/redteam-display.sh"), encoding: .utf8)
        let pattern = try NSRegularExpression(pattern: #""[a-z0-9$-]+\|([^"]+)""#)
        var reached = Set<String>()
        var sheets = Set<String>()
        for match in pattern.matches(in: script, range: NSRange(script.startIndex..., in: script)) {
            guard let r = Range(match.range(at: 1), in: script) else { continue }
            let select = String(script[r])
                .replacingOccurrences(of: "$ITEM", with: "RED-1").replacingOccurrences(of: "$MERGE_ITEM", with: "RED-3")
                .replacingOccurrences(of: "$COMPANY_ID", with: "c1").replacingOccurrences(of: "$ASK_ID", with: "a1")
                .replacingOccurrences(of: "$SEAT", with: "engineer-9")
                .replacingOccurrences(of: "$C", with: Self.canary).replacingOccurrences(of: "$n", with: "1")
            let target = try #require(SelectTarget(select), Comment(rawValue: "unparsed select: \(select)"))
            if case .sheet(let s) = target { sheets.insert(s.idText) }
            reached.insert(String(String(describing: target).prefix { $0.isLetter || $0.isNumber }))
        }
        #expect(declared.subtracting(reached).isEmpty, "SelectTarget cases the red-team script never takes: \(declared.subtracting(reached).sorted())")
        // Every sheet: the map's vacancy sheets through `vacancy:<handle>` and `fill-vacancy:<seat>` (G13).
        #expect(sheets.map { String($0.prefix { $0 != ":" }) }.sorted() == ["fill", "hire", "mergeSettings", "newCompany", "newItem", "vacancy"])
    }
}
