import Foundation
import BrahmaCore

extension AppModel {
    /// The releases' raw rows (Plan G6: internal; `releaseRows` is what is drawn).
    var releaseRecordRows: [ReleaseRow] { ReleaseRows.make(snapshot.releases, handles: handles, timeZone: ownerTimeZone) }

    /// Plan G6 (D1): the releases as drawn, through the selected company's gate.
    public var releaseRows: [ShownReleaseRow] {
        let gate = displayGate(for: selectedCompanyId)
        let tz = ownerTimeZone
        return releaseRecordRows.map { ShownRows.release($0, gate: gate, timeZone: tz) }
    }

    /// Plan G6: the PATH TO LIVE milestone chips as drawn (engine-composed titles, gated as lines).
    public var milestoneChips: [(id: String, title: Shown, tone: ReleaseTone)] {
        let gate = displayGate(for: selectedCompanyId)
        return MilestoneChips.make(snapshot.releases.milestones).map { ($0.id.raw, gate.line($0.title, max: 400), $0.tone) }
    }

    /// Plan G6: the HOSTING grid's values as drawn (owner-typed settings and the smoke list, each a gated line).
    public var hostingSummary: [(label: StaticString, value: Shown)] {
        let gate = displayGate(for: selectedCompanyId)
        let h = snapshot.releases.hosting
        func one(_ s: String?) -> Shown { s.map { gate.line($0, max: 400) } ?? .engine("—") }
        let smoke = h.flatMap { $0.smoke.isEmpty ? nil : $0.smoke.map { "\($0.method) \($0.path)" + ($0.expectStatus.map { " \($0)" } ?? "") }
                                                     .joined(separator: " · ") }
        return [("Provider", one(h?.provider.title)), ("Project", one(h?.project)), ("URL", one(h?.productionURL)),
                ("Domain", one(h?.customDomain)), ("Build", one(h?.build)), ("Output", one(h?.outputDir)), ("Smoke", one(smoke))]
    }

    public var mainHealth: MainHealth { MainHealth.make(snapshot.releases, mainHead: snapshot.releases.mainHead) }

    /// The Releases sidebar chip: open releases.
    public var openReleaseCount: Int { snapshot.releases.openCount }

    /// Owner: roll back the live release (`Store.requestRollback`; the engine runs the recorded commands).
    public func rollback(releaseRef: String) async {
        guard let companyId = selectedCompanyId else { return }
        await ownerWrite("roll back") { store in try store.requestRollback(companyId: companyId, releaseRef: releaseRef, by: .owner) }
    }

    /// Owner: run the smoke check on `main` now.
    public func runMainSmoke() async {
        guard let companyId = selectedCompanyId else { return }
        await ownerWrite("run the smoke check") { store in try store.requestManualSmoke(companyId: companyId, by: .owner) }
    }

    public func saveHosting(_ form: HostingForm) async {
        guard let companyId = selectedCompanyId else { return }
        // Ruling G-R15: a locked field is kept as stored; a placeholder left in a field the save writes is refused, here.
        let f: HostingForm
        do {
            let slug = selectedCompany?.company.slug ?? ""
            f = try form.writable(stored: HostingForm(try store.hosting(companyId: companyId), companySlug: slug))
        } catch {
            errorMessage = (error as? WorkError)?.message ?? "\(error)"
            return
        }
        if let message = f.validate() { errorMessage = message; return }
        await ownerWrite("save hosting") { store in
            try store.setHosting(companyId: companyId, by: .owner, provider: f.provider, project: f.project, accountId: f.accountId,
                                 productionURL: f.productionURL)
        }
    }

    // MARK: Deploy asks (ownerDecide only)

    public func deployCard(for askId: String) -> DeployCard? {
        guard let ask = snapshot.work.inbox.first(where: { $0.id == askId }), ask.kind == .deploy else { return nil }
        return DeployCard.make(ask: ask, shownTitle: snapshot.work.shownTitles[askId] ?? Store.titleHeldText, release: snapshot.deployReleases[askId],
                               health: mainHealth, handles: handles)
    }

    public func approveDeploy(askId: String) async { await decide(askId: askId, approve: true) }

    public func rejectDeploy(askId: String, note: String) async { await decide(askId: askId, approve: false, note: note) }

    // MARK: Human tasks (completeHumanTask / declineHumanTask only)

    public func humanTaskCard(for askId: String) -> HumanTaskCard? {
        guard let ask = snapshot.work.inbox.first(where: { $0.id == askId }), ask.kind == .humanTask else { return nil }
        let keys = Dictionary(snapshot.work.items.map { ($0.id, $0.key) }, uniquingKeysWith: { a, _ in a })
        return HumanTaskCard.make(ask: ask, shownTitle: snapshot.work.shownTitles[askId] ?? Store.titleHeldText, handles: handles, itemKeys: keys)
    }

    /// Secrets go to the owner's vault (`ownerSecretVault`); without one nothing is stored.
    public func completeHumanTask(askId: String, form: HumanTaskForm) async {
        guard let companyId = selectedCompanyId else { return }
        if let card = humanTaskCard(for: askId), let message = form.validate(card) { errorMessage = message; return }
        guard let vault = ownerSecretVault else {
            errorMessage = "No secrets vault is available in this app, so nothing was stored."
            return
        }
        let values = form.values
        await ownerAct("complete the task") { store, owner in
            try store.completeHumanTask(companyId: companyId, askId: askId, values: values, vault: vault, owner: owner)
        }
    }

    public func declineHumanTask(askId: String, note: String) async {
        guard let companyId = selectedCompanyId else { return }
        await ownerAct("decline the task") { store, owner in try store.declineHumanTask(companyId: companyId, askId: askId, note: note, owner: owner) }
    }
}
