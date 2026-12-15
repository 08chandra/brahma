import Testing
import Foundation
@testable import BrahmaCore
@testable import BrahmaModel
@testable import BrahmaFoundation
@testable import BrahmaAppModel
import BrahmaSafety

/// Plan G final fix wave: the items the whole-branch review returned (NEEDS FIX WAVE), one test group per item.
@MainActor @Suite(.scratch) struct FinalFixWaveGTests {
    static let value = "Fw9QzK7p2" + "LmXw4Rt8B"
    static var gate: DisplayGate { DisplayGate(knownValues: [("FW_KEY", value)]) }

    static func lintHit(_ rule: DisplayLint.Rule, _ text: String) -> Bool { !DisplayLint.hits(rule, in: text).isEmpty }

    // MARK: MUST 1: a human task's field label is the field's title and accessibility label

    @Test func humanTaskFieldLabelIsDrawnGated() throws {
        let task = HumanTask(template: nil, title: "Paste the URL", steps: ["Open it"], links: [],
                             fields: [HumanTaskField(name: "posted_url", label: "Paste \(Self.value) here", kind: .url, required: false),
                                      HumanTaskField(name: "other", label: "Post URL", kind: .url, required: false)])
        let card = try #require(HumanTaskCard.make(ask: try LiveCardsTests.taskAsk(task), shownTitle: task.title, handles: [:], itemKeys: [:]))
        let held = card.shownLabel(card.fields[0], gate: Self.gate)
        #expect(held.isWithheld && !held.text.contains(Self.value))
        let clean = card.shownLabel(card.fields[1], gate: Self.gate)
        #expect(clean.text == "Post URL" && !clean.isWithheld)
        #expect(card.shownLabel(card.fields[1], gate: .unread).isWithheld, "unread values: withheld")
    }

    @Test func fieldTitlesAndCoreStringsAreLinted() {
        // titleInit covers the text inputs and the other titled controls.
        for s in ["TextField(field.label, text: b)", "SecureField(field.label, text: b)", "Stepper(row.title, value: $n)",
                  "DatePicker(x.name, selection: $d)", "Toggle(flag.title, isOn: $on)", "Picker(p.title, selection: $s) {}",
                  "Menu(m.title) {}"] {
            #expect(Self.lintHit(.titleInit, s), "\(s)")
        }
        #expect(!Self.lintHit(.titleInit, #"TextField("Main check", text: $form.command)"#))
        #expect(!Self.lintHit(.titleInit, "TextField(shown: card.shownLabel(field, gate: gate), text: b)"))
        #expect(!Self.lintHit(.titleInit, "TextField(text: $t, prompt: Text(shown: p)) { EmptyView() }"))
        // coreStrings: a Core `String` property straight into a view's title or text, labelled or not.
        #expect(DisplayLint.coreStringNames.contains("label"), "HumanTaskField.label is a Core String property")
        #expect(Self.lintHit(.coreStrings, "SecureField(field.label, text: binding(field.name))"))
        #expect(Self.lintHit(.coreStrings, "TextField(\n  field.label, text: b)"))
        #expect(Self.lintHit(.coreStrings, "Text(verbatim: field.label)"))
        #expect(Self.lintHit(.coreStrings, "Toggle(model.item.title, isOn: $on)"))
        #expect(!Self.lintHit(.coreStrings, "TextField(shown: card.shownLabel(field, gate: gate), text: b)"))
        #expect(!Self.lintHit(.coreStrings, "Text(shown: gate.line(field.label))"))
        #expect(!Self.lintHit(.coreStrings, "GatedText(row.title)"))
        #expect(!Self.lintHit(.coreStrings, #"TextField("Name", text: $form.name)"#))
        #expect(!Self.lintHit(.coreStrings, "Text(field.label(for: x))"), "a call is not a stored String")
    }

    @Test func fieldTitleRulesAreZero() throws {
        let counts = try DisplayLint.scanLines()
        #expect(counts[.titleInit, default: [:]].isEmpty, "\(counts[.titleInit, default: [:]])")
        #expect(counts[.coreStrings, default: [:]].isEmpty, "\(counts[.coreStrings, default: [:]])")
    }

    // MARK: MUST 2: a gate change never drops an edit (D6)

    @Test func itemFormKeepsEditsWhenTheGateChanges() {
        var form = ItemForm()
        form.title = "Rotate \(Self.value) today"
        form.description = "my unsaved edit"
        form.checkCommand = "swift test"
        // A gate that holds nothing in the form: the form is the same, no notice.
        let none = ItemForm().regated(by: DisplayGate(knownValues: [("OTHER", "Zz9" + "QqWwEeRrTt5")]))
        #expect(none.notice == nil && none.form == ItemForm())
        let clean = form.regated(by: DisplayGate(knownValues: [("OTHER", "Zz9" + "QqWwEeRrTt5")]))
        #expect(clean.notice == nil && clean.form == form)
        // The value is stored now: only the title is redacted; the edits in the other fields stay.
        let after = form.regated(by: Self.gate)
        #expect(after.notice == EngineLabels.redactedMidEdit)
        #expect(!after.form.title.contains(Self.value) && after.form.title.contains("[redacted"))
        #expect(after.form.redactedFields == [.title] && after.form.lockedFields.isEmpty)
        #expect(after.form.description == "my unsaved edit" && after.form.checkCommand == "swift test")
        #expect(after.form.saveRefusal(opened: nil, gate: Self.gate) != nil, "the placeholder blocks the save")
        // Unread values change nothing here (the view hides the form, paused): the draft is kept.
        let unread = form.regated(by: .unread)
        #expect(unread.notice == nil && unread.form == form)
    }

    @Test func pageEditorPausesInsteadOfClosing() throws {
        let (store, paths) = try makeHome()
        let company = try store.createCompany(name: "Acme", goal: "Build", workspacesRoot: paths.workspaces)
        final class Box: @unchecked Sendable { var gate: DisplayGate = .unread }
        let box = Box()
        let hb = HandbookModel(store: store, companyId: company.id, paths: paths, secretVault: MemoryVault(),
                               displayGate: { box.gate }, refreshGate: {})
        let draft = "# Notes\n\nmy unsaved edit"
        // A transient unread vault: paused (never closed), with the engine's notice.
        #expect(hb.editorGate(draft) == .paused && hb.editorGate(draft).notice == EngineLabels.editingPaused)
        // It reads again: the same draft is editable.
        box.gate = DisplayGate(knownValues: [("OTHER", "Zz9" + "QqWwEeRrTt5")])
        #expect(hb.editorGate(draft) == .editable(try #require(box.gate.redacted(draft))))
        // A value stored meanwhile: redacted, the rest of the draft kept.
        box.gate = Self.gate
        guard case .editable(let redacted) = hb.editorGate(draft + " " + Self.value) else { Issue.record("not editable"); return }
        #expect(redacted.heldValue && redacted.text.hasPrefix(draft) && !redacted.text.contains(Self.value))
    }

    /// The views: the backlog form re-opens only when the item changes, re-gates on a gate change, and the page editor never
    /// closes itself (source pins).
    @Test func editorsKeepEditsAcrossGateChanges() throws {
        let views = DisplayLint.packageRoot.appending(path: "Sources/BrahmaApp/Views")
        let backlog = try String(contentsOf: views.appending(path: "BacklogView.swift"), encoding: .utf8)
        #expect(backlog.contains(".task(id: item.updatedAt)") && !backlog.contains("FormKey("))
        #expect(backlog.contains(".onChange(of: model.displayGate(for: item).fingerprint)") && backlog.contains("current.regated(by:"))
        #expect(backlog.contains("EngineLabels.editingPaused"))
        let kb = try String(contentsOf: views.appending(path: "Handbook/KBEditSheet.swift"), encoding: .utf8)
        let onChange = try #require(kb.range(of: ".onChange(of: handbook.gateToken)"))
        #expect(!kb[onChange.lowerBound...].contains("close()"), "the gate change never closes the editor")
        #expect(kb.contains("handbook.editorGate(text)") && kb.contains("hold != nil"))
    }

    // MARK: Ruling G-R15: a field prefilled from stored company data opens through the gate

    @Test func mergeSettingsPrefillIsRedactedOrLocked() {
        let stored = MergeSettings(mainCheck: CheckSpec(command: "deploy --token \(Self.value) && swift test", timeoutSeconds: 120),
                                   batchSize: 2, strategy: .ff)
        let form = MergeSettingsForm(stored, gate: Self.gate)
        #expect(!form[.mainCheckCommand].contains(Self.value) && form[.mainCheckCommand].contains("[redacted"))
        #expect(form.redactedFields == [.mainCheckCommand] && form[.timeoutSeconds] == "120")
        #expect(form.saveRefusal(opened: form, gate: Self.gate) != nil, "a redacted field blocks the save untouched")
        var fixed = form
        fixed[.mainCheckCommand] = "swift test"
        #expect(fixed.saveRefusal(opened: form, gate: Self.gate) == nil)
        // Unread values: every non-empty field locked (withheld, read-only), an empty one left alone.
        let blind = MergeSettingsForm(MergeSettings(mainCheck: nil, batchSize: 2, strategy: .ff), gate: .unread)
        #expect(blind[.mainCheckCommand].isEmpty && blind.lockedFields == [.timeoutSeconds])
        let locked = MergeSettingsForm(stored, gate: .unread)
        #expect(locked.lockedFields == [.mainCheckCommand, .timeoutSeconds] && locked[.mainCheckCommand] == RefBodies.withheldText)
        // A clean command opens as stored.
        let clean = MergeSettingsForm(MergeSettings(mainCheck: CheckSpec(command: "swift test", timeoutSeconds: 60), batchSize: 1, strategy: .ff),
                                      gate: Self.gate)
        #expect(clean == MergeSettingsForm(MergeSettings(mainCheck: CheckSpec(command: "swift test", timeoutSeconds: 60), batchSize: 1, strategy: .ff)))
    }

    @Test func saveMergeSettingsKeepsLockedAndRefusesPlaceholders() async throws {
        let w = try await WorkWorld.make()
        let stored = MergeSettings(mainCheck: CheckSpec(command: "deploy --token \(Self.value)", timeoutSeconds: 120), batchSize: 2, strategy: .ff)
        try w.store.setMergeSettings(companyId: w.company.id, stored, by: .owner)
        try w.store.setSecret(companyId: w.company.id, name: "FW_KEY", value: Self.value, isTest: true, vault: w.model.secretVault)
        await w.model.refreshDisplayGates(force: true)
        await w.model.tick(forceSnapshot: true)
        let form = w.model.gatedMergeSettingsForm
        #expect(form.redactedFields == [.mainCheckCommand] && !form[.mainCheckCommand].contains(Self.value))
        #expect(await w.model.saveMergeSettings(form) == false)
        #expect(w.model.errorMessage?.contains("[redacted") == true && w.model.errorMessage?.contains(Self.value) == false)
        #expect(try w.store.mergeSettings(companyId: w.company.id) == stored, "nothing written")
        // A locked field is kept as stored whatever the form holds; the other fields save.
        var locked = MergeSettingsForm(stored, gate: .unread)
        locked.batchSize = "3"
        #expect(await w.model.saveMergeSettings(locked))
        #expect(try w.store.mergeSettings(companyId: w.company.id).mainCheck?.command == stored.mainCheck?.command)
        #expect(try w.store.mergeSettings(companyId: w.company.id).batchSize == 3)
    }

    @Test func hostingAndPushPrefillsAreGated() async throws {
        let h = HostingSettings(companyId: "c", provider: .cloudflarePages, project: "acme", accountId: "acct-\(Self.value)",
                                productionURL: "https://acme.pages.dev/?k=\(Self.value)", updatedAt: Date())
        let form = HostingForm(h, companySlug: "acme", gate: Self.gate)
        #expect(form.project == "acme" && form.redactedFields == [.accountId, .productionURL])
        #expect(!form.accountId.contains(Self.value) && !form.productionURL.contains(Self.value))
        #expect(form.saveRefusal(opened: form, gate: Self.gate) != nil)
        // A gate change mid-edit keeps the owner's edit in a clean field.
        var edited = HostingForm(HostingSettings(companyId: "c", provider: .cloudflarePages, project: "acme", accountId: nil,
                                                 productionURL: "https://x.\(Self.value).dev", updatedAt: Date()),
                                 companySlug: "acme", gate: DisplayGate(knownValues: []))
        edited.project = "acme-two"
        let re = edited.regated(by: Self.gate)
        #expect(re.notice == EngineLabels.redactedMidEdit && re.form.project == "acme-two" && re.form.redactedFields == [.productionURL])

        var prefs = OwnerPrefs.defaults
        prefs.pushTopic = "alerts-\(Self.value)"
        let push = PushNtfyForm(prefs, gate: Self.gate)
        #expect(!push.topic.contains(Self.value) && push.redactedFields == [.topic] && push.server == prefs.pushServer)
        #expect(push.saveRefusal(opened: push, gate: Self.gate) != nil)
        #expect(PushNtfyForm(prefs, gate: .unread).lockedFields == [.topic, .server])

        // The hosting save keeps a locked field as stored.
        let w = try await WorkWorld.make()
        try w.store.setHosting(companyId: w.company.id, by: .owner, provider: .cloudflarePages, project: "acme", accountId: "acct-\(Self.value)",
                               productionURL: "")
        await w.model.tick(forceSnapshot: true)
        var locked = HostingForm(w.model.snapshot.releases.hosting, companySlug: w.company.slug, gate: .unread)
        #expect(locked.lockedFields.contains(.accountId))
        locked.provider = .cloudflarePages
        await w.model.saveHosting(locked)
        #expect(w.model.errorMessage == nil)
        #expect(try w.store.hosting(companyId: w.company.id)?.accountId == "acct-\(Self.value)", "locked: kept as stored")
    }

    /// The views open these forms through the gate (source pins).
    @Test func settingsViewsOpenPrefillsThroughTheGate() throws {
        let views = DisplayLint.packageRoot.appending(path: "Sources/BrahmaApp/Views")
        func src(_ f: String) throws -> String { try String(contentsOf: views.appending(path: f), encoding: .utf8) }
        let merge = try src("MergeSettingsSheet.swift")
        #expect(merge.contains("model.gatedMergeSettingsForm") && merge.contains("form.lockedFields.contains(.mainCheckCommand)"))
        let hosting = try src("HostingPanel.swift")
        #expect(hosting.contains("gate: model.companyGate)") && hosting.contains("form.lockedFields.contains(which)"))
        #expect(!hosting.contains("HostingForm(hosting, companySlug: model.selectedCompany?.company.slug ?? \"\")\n"))
        let settings = try src("CompanySettingsView.swift")
        #expect(settings.contains("PushNtfyForm(prefs, gate: gate)") && !settings.contains("topic = prefs.pushTopic"))
    }

    // MARK: Should-fix 4: every link the app opens is checked at the click

    /// Each `NSWorkspace.shared.open(` of a URL in the app runs only after `linkHandoffRefusal` (ReleasesView's shape), checked
    /// within the six lines before it; `FileCardView` opens a gated copy (`OpenInHandoff`), not a link.
    @Test func everyLinkOpenIsCheckedAtTheClick() throws {
        var unchecked: [String] = []
        for (path, text) in try DisplayLint.sources(under: "Sources/BrahmaApp", root: DisplayLint.packageRoot)
        where path != "Sources/BrahmaApp/Views/Preview/FileCardView.swift" {
            let lines = DisplayLint.code(text).split(separator: "\n", omittingEmptySubsequences: false)
            for (i, line) in lines.enumerated() where line.contains("NSWorkspace.shared.open(") {
                let before = lines[max(0, i - 6)...i].joined(separator: "\n")
                if !before.contains("linkHandoffRefusal(") { unchecked.append("\(path):\(i + 1)") }
            }
        }
        #expect(unchecked.isEmpty, "\(unchecked)")
    }

    // MARK: Should-fix 5: only the startup error path mints a Shown under the no-values gate

    @Test func bootTextIsTheStartupPathOnly() throws {
        let root = DisplayLint.packageRoot
        for (path, text) in try DisplayLint.sources(under: "Sources/BrahmaApp", root: root) {
            let code = DisplayLint.code(text)
            if path != "Sources/BrahmaApp/Views/StartupErrorView.swift" { #expect(!code.contains("BootText."), "\(path)") }
            if path != "Sources/BrahmaApp/AppDelegate.swift" { #expect(!code.contains("BootError("), "\(path)") }
        }
        let boot = DisplayLint.code(try String(contentsOf: root.appending(path: "Sources/BrahmaAppModel/Display/BootText.swift"), encoding: .utf8))
        #expect(boot.range(of: #"public\s+static\s+func\s+\w+\s*\([^)]*:\s*(?:String|CompanyText|some\s+StringProtocol)\b"#,
                           options: .regularExpression) == nil, "no public entry takes a String")
        #expect(boot.contains("private static func line(_ s: String"))
        let stopped = BootText.stopped(enginePid: 42, signalled: 3)
        #expect(!stopped.isWithheld && stopped.text.hasPrefix("Asked the running engine (pid 42) to quit. Signalled 3 turn"))
        #expect(BootText.stopped(enginePid: nil, signalled: 0).text.hasPrefix("No running engine found. Signalled 0 turn"))
        let error = BootError(path: "/tmp/x/brahma.sqlite", message: "disk I/O error", integrityProblem: "row 3 missing")
        #expect(BootText.path(error).text == "/tmp/x/brahma.sqlite" && BootText.detail(error).text == "row 3 missing")
    }

    // MARK: Should-fix 9: a board drag carries no company text

    /// The board card's drag payload is the item's engine id (a UUID), never its key: a key's prefix is the company's text,
    /// and a drag's plain text can be dropped into any app. The drop resolves the id back to the item.
    @Test func boardDragCarriesTheEngineIdOnly() async throws {
        let w = try await WorkWorld.make()
        let item = try w.store.createWorkItem(companyId: w.company.id, by: .owner, draft: WorkItemDraft(
            type: .task, title: "Ship it", description: "", acceptanceCriteria: "done"))
        await w.model.tick(forceSnapshot: true)
        #expect(UUID(uuidString: item.id) != nil, "an engine id, not company text")
        #expect(w.model.item(dragId: item.id)?.key == item.key)
        #expect(w.model.item(dragId: item.key) == nil, "a key dropped from outside resolves to nothing")
        let board = try String(contentsOf: DisplayLint.packageRoot.appending(path: "Sources/BrahmaApp/Views/BoardView.swift"), encoding: .utf8)
        #expect(board.contains(".draggable(row.id)") && !board.contains(".draggable(row.actionKey)"))
        #expect(board.contains("model.item(dragId:"))
    }

    // MARK: Should-fix 8: the tail's ASCII fast path drops what the full test drops

    @Test func asciiFastPathMatchesTheFullTest() {
        for v in 0..<128 {
            let s = Unicode.Scalar(UInt8(v))
            let full = CharacterSet.whitespacesAndNewlines.contains(s) || CharacterSet.controlCharacters.contains(s)
                || s.properties.generalCategory == .format || s.properties.isDefaultIgnorableCodePoint
            #expect(ValuePieces.isDropped(s) == full, Comment(rawValue: String(v, radix: 16)))
        }
    }

    // MARK: Red team: the merge scenario's engine finds its helper

    /// Since Plan S the engine finds brahma-helper beside its own executable (`HelperBinary.verifySibling`), so the dev merge
    /// scenario's engine must be given the CLI's absolute path, not the bare name `brahma` (its submit failed to stage, and the
    /// red-team seed's release scenario then blocked the item).
    @Test func mergeScenarioEngineGetsTheAbsoluteExecutable() throws {
        let root = DisplayLint.packageRoot
        let scenario = try String(contentsOf: root.appending(path: "Sources/BrahmaCore/Merge/DevMergeScenario.swift"), encoding: .utf8)
        #expect(!scenario.contains("mcpExecutable: \"brahma\""))
        let dev = try String(contentsOf: root.appending(path: "Sources/brahma/DevCommands.swift"), encoding: .utf8)
        #expect(dev.contains("executable: Bundle.main.executablePath ?? CommandLine.arguments[0]"))
        if case .allow = HelperBinary.verifySibling(of: "brahma", forbiddenRoots: []) { Issue.record("a bare name has no sibling") }
    }
}
