import SwiftUI
import BrahmaCore
import BrahmaAppModel

/// Company › SETTINGS: PERMISSIONS (the profile chooser with the Full confirmation and role overrides), NETWORK (Bash egress
/// and WebFetch domains, local binding, toolchain read paths), SECRETS (names and flags; values go to the vault through the
/// secret sheet), HOSTING (Plan L: provider, project, account, production URL), LANDING and ISSUES (Plan X8: landing mode,
/// engine merge, grant status, PR landings; linked trackers and the trust list) and NOTIFICATIONS (banners, quiet hours,
/// digest time, phone alerts with `Send test`), then Plan X1 Task 18's BILLING and MODELS (`BillingModel`).
struct CompanySettingsView: View {
    let model: AppModel

    private var settings: SettingsModel { model.settings }
    private var gate: DisplayGate { model.companyGate }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: BrahmaTheme.spaceS) {
                    PermissionsPanel(settings: settings, gate: gate)
                    NetworkPanel(settings: settings, gate: gate)
                    SecretsPanel(settings: settings, gate: gate).id(SettingsSection.secrets)
                    HostingPanel(model: model).id(model.selectedCompany?.id)
                    LandingPanel(pr: model.pr, gate: gate).id(model.selectedCompany?.id)
                    IssuesPanel(pr: model.pr, gate: gate).id(model.selectedCompany?.id)
                    NotificationsPanel(settings: settings, gate: gate).id(SettingsSection.notifications)
                    BillingPanel(billing: model.billing, gate: gate).id(SettingsSection.billing)
                    ModelsPanel(billing: model.billing, gate: gate) { model.settingsScroll = .secrets }.id(SettingsSection.models)
                    // Plan O Task O16: brings a hidden setup card back.
                    SetupRestorePanel(model: model)
                }
                .padding(BrahmaTheme.spaceS)
            }
            .onChange(of: model.settingsScroll, initial: true) { _, section in
                guard let section else { return }
                // After the panels laid out (a launch target arrives before the first layout).
                Task { @MainActor in
                    withAnimation { proxy.scrollTo(section, anchor: .top) }
                    model.settingsScroll = nil
                }
            }
        }
        .background(BrahmaTheme.bg0)
        .task(id: model.selectedCompany?.id) {
            await settings.reload()
            await model.billing.reload()
            await model.pr.reload()
        }
        // X1-48: while shown, the tick rereads Billing (spend and probe results stay live).
        .onAppear { model.billing.appeared() }
        .onDisappear { model.billing.disappeared() }
        // The pending value is handed to the actions: the binding's reset on dismissal never changes what is confirmed.
        .alert("Switch to Full?", isPresented: Binding(get: { settings.pendingFull != nil }, set: { if !$0 { settings.pendingFull = nil } }),
               presenting: settings.pendingFull) { pending in
            Button("Switch to Full", role: .destructive) { Task { await settings.confirmFull(pending) } }
            Button("Cancel", role: .cancel) { settings.pendingFull = nil }
        } message: { pending in
            Text(shown: settings.shownFullConfirmation(pending, gate: gate))
        }
    }
}

/// A `monoSmall` `danger` line for the model's last refusal.
private struct ErrorLine: View {
    let error: Shown?

    var body: some View {
        if let error {
            GatedText(error).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.danger)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Permissions

private struct PermissionsPanel: View {
    let settings: SettingsModel
    /// Plan G11: the company's gate, for the model's refusals.
    let gate: DisplayGate
    @State private var overrideRole: EntityID?
    @State private var overrideProfile: PermissionProfile = .sandboxed

    var body: some View {
        Panel(title: "Permissions", accessory: {
            if settings.profile == .full || settings.roleProfiles.values.contains(.full) { DangerChip(label: "Full access") }
        }, content: {
            VStack(alignment: .leading, spacing: BrahmaTheme.spaceM) {
                CapsLabel("Profile for every agent turn")
                VStack(alignment: .leading, spacing: BrahmaTheme.spaceS) {
                    ForEach(SettingsModel.profileOrder, id: \.self) { profile in
                        ProfileOption(profile: profile, selected: settings.profile == profile) {
                            Task { await settings.setProfile(profile) }
                        }
                    }
                }
                Hairline()
                CapsLabel("Role overrides")
                if settings.roleProfiles.isEmpty {
                    Text(verbatim: "NONE: every role runs the company's profile").font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2)
                }
                ForEach(settings.roleProfiles.sorted(by: { $0.key < $1.key }), id: \.key) { role, profile in
                    HStack(spacing: BrahmaTheme.spaceS) {
                        Text(shown: gate.line(role)).font(BrahmaTheme.mono).foregroundStyle(BrahmaTheme.text0).frame(width: 140, alignment: .leading)
                        StatusChip(label: profile.segmentTitle, color: profile == .full ? BrahmaTheme.danger : BrahmaTheme.ready)
                        Spacer()
                        Button("Remove") { Task { await settings.clearRoleProfile(role) } }.buttonStyle(.brahma)
                    }
                }
                HStack(spacing: BrahmaTheme.spaceS) {
                    Picker("Role", selection: $overrideRole) {
                        Text(verbatim: "Role…").tag(EntityID?.none)
                        ForEach(settings.roleChoices(gate)) { Text(shown: $0.shown).tag(EntityID?.some($0.id)) }
                    }
                    .labelsHidden().frame(width: 160)
                    Segmented(options: SettingsModel.profileOrder.map { ($0, $0.segmentTitle) },
                              selection: overrideProfile, label: "Override profile") { overrideProfile = $0 }
                    Button("Set for role") {
                        guard let role = overrideRole else { return }
                        let profile = overrideProfile
                        Task { if await settings.setProfile(profile, role: role) { overrideRole = nil } }
                    }
                    .buttonStyle(.brahma).disabled(overrideRole == nil)
                }
                ErrorLine(error: settings.shownError(gate: gate))
            }
        })
    }
}

/// One radio-style row of the profile chooser: title, detail, and the privacy caveat under Workspace and Full.
private struct ProfileOption: View {
    let profile: PermissionProfile
    let selected: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            HStack(alignment: .top, spacing: BrahmaTheme.spaceS) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 12))
                    .foregroundStyle(selected ? BrahmaTheme.accent : BrahmaTheme.text2)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: BrahmaTheme.spaceS) {
                        Text(shown: SettingsModel.profileTitle(profile)).font(BrahmaTheme.bodyStrong)
                            .foregroundStyle(profile == .full ? BrahmaTheme.danger : BrahmaTheme.text0)
                        if profile == .sandboxed { StatusChip(label: "Default", color: BrahmaTheme.text2) }
                    }
                    Text(shown: SettingsModel.profileDetail(profile)).font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text1)
                        .fixedSize(horizontal: false, vertical: true)
                    if let caveat = SettingsModel.caveat(for: profile) {
                        Text(shown: caveat).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(BrahmaTheme.spaceS)
            .background(selected ? BrahmaTheme.bg4 : BrahmaTheme.bg2)
            .overlay(RoundedRectangle(cornerRadius: BrahmaTheme.radius).strokeBorder(selected ? BrahmaTheme.accent : BrahmaTheme.line, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - Network

private struct NetworkPanel: View {
    let settings: SettingsModel
    /// Plan G11: the company's gate, for the model's refusals.
    let gate: DisplayGate
    @State private var domain = ""
    @State private var webDomain = ""
    @State private var toolPath = ""

    var body: some View {
        Panel(title: "Network") {
            VStack(alignment: .leading, spacing: BrahmaTheme.spaceM) {
                Toggle(isOn: Binding(get: { settings.networkClosed }, set: { on in Task { await settings.setNetworkClosed(on) } })) {
                    Text(shown: SettingsModel.networkClosedText).font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text0)
                }
                .toggleStyle(.switch).tint(BrahmaTheme.accent).controlSize(.small)
                Hairline()
                list(title: "Bash egress domains", owner: settings.gatedDomains(web: false), defaults: settings.gatedDefaultDomains(web: false), web: false, text: $domain)
                Hairline()
                list(title: "WebFetch domains", owner: settings.gatedDomains(web: true), defaults: settings.gatedDefaultDomains(web: true), web: true, text: $webDomain)
                Hairline()
                Toggle(isOn: Binding(get: { settings.localBinding }, set: { on in Task { await settings.setLocalBinding(on) } })) {
                    Text(shown: SettingsModel.localBindingText).font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text0)
                }
                .toggleStyle(.switch).tint(BrahmaTheme.accent).controlSize(.small)
                Hairline()
                CapsLabel("Toolchain read paths")
                if settings.gatedToolchainPaths.isEmpty {
                    Text(verbatim: "NONE").font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2)
                }
                ForEach(settings.gatedToolchainPaths, id: \.self) { path in
                    HStack(spacing: BrahmaTheme.spaceS) {
                        Text(shown: gate.line(path, max: 400)).font(BrahmaTheme.mono).foregroundStyle(BrahmaTheme.text0).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Button("Remove") { Task { await settings.removeToolchainPath(path) } }.buttonStyle(.brahma)
                    }
                }
                HStack(spacing: BrahmaTheme.spaceS) {
                    TextField("Path", text: $toolPath, prompt: Text(verbatim: "/opt/homebrew or ~/.rustup")).brahmaField()
                    Button("Add path") {
                        let p = toolPath
                        Task { if await settings.addToolchainPath(p) { toolPath = "" } }
                    }
                    .buttonStyle(.brahma).disabled(toolPath.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Text(verbatim: "Read-only on every turn when it exists. Paths overlapping your home's protected places, the data home or another workspace are refused.")
                    .font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2).fixedSize(horizontal: false, vertical: true)
                ErrorLine(error: settings.shownError(gate: gate))
            }
        }
    }

    private func list(title: StaticString, owner: [CompanyText], defaults: [CompanyText], web: Bool, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: BrahmaTheme.spaceS) {
            CapsLabel(title)
            FlowChips(items: defaults.map { ($0, false) } + owner.map { ($0, true) }, gate: gate) { domain in
                Task { await settings.removeDomain(domain, web: web) }
            }
            HStack(spacing: BrahmaTheme.spaceS) {
                TextField("Domain", text: text, prompt: Text(shown: web ? .engine("docs.stripe.com or *.example.com") : .engine("api.stripe.com"))).brahmaField()
                Button("Add") {
                    let d = text.wrappedValue
                    Task { if await settings.addDomain(d, web: web) { text.wrappedValue = "" } }
                }
                .buttonStyle(.brahma).disabled(text.wrappedValue.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }
}

/// Domain chips: defaults in `text2`, owner-added ones removable.
private struct FlowChips: View {
    let items: [(CompanyText, Bool)]
    /// Plan G12a: the company's gate (a domain is owner- or agent-written).
    let gate: DisplayGate
    let remove: (CompanyText) -> Void

    var body: some View {
        let columns = [GridItem(.adaptive(minimum: 240), spacing: BrahmaTheme.spaceXS, alignment: .leading)]
        LazyVGrid(columns: columns, alignment: .leading, spacing: BrahmaTheme.spaceXS) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(spacing: 4) {
                    GatedText(gate.line(item.0, max: 400)).font(BrahmaTheme.monoSmall).foregroundStyle(item.1 ? BrahmaTheme.text0 : BrahmaTheme.text2)
                        .lineLimit(1).truncationMode(.middle)
                    if item.1 {
                        Button { remove(item.0) } label: {
                            Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(BrahmaTheme.text1)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(shown: gate.line("Remove \(item.0)", max: 400))
                    } else {
                        Text(verbatim: "default").font(BrahmaTheme.monoTiny).foregroundStyle(BrahmaTheme.text2)
                    }
                }
                .padding(.horizontal, 6)
                .frame(height: BrahmaTheme.chipHeight)
                .background(RoundedRectangle(cornerRadius: BrahmaTheme.radius).fill(item.1 ? BrahmaTheme.bg4 : BrahmaTheme.bg3))
                .overlay(RoundedRectangle(cornerRadius: BrahmaTheme.radius).strokeBorder(item.1 ? BrahmaTheme.lineStrong : BrahmaTheme.line, lineWidth: 1))
            }
        }
    }
}

// MARK: - Secrets

private struct SecretsPanel: View {
    let settings: SettingsModel
    /// Plan G11: the company's gate, for the model's refusals.
    let gate: DisplayGate
    @State private var showSheet = false
    @State private var confirmRemove: String?

    var body: some View {
        Panel(title: "Secrets", padded: false, accessory: {
            Button { showSheet = true } label: { Label("Add secret", systemImage: "plus") }.buttonStyle(.brahmaPrimary)
        }, content: {
            VStack(spacing: 0) {
                HStack(spacing: BrahmaTheme.spaceS) {
                    ColumnHeader("Name").frame(width: 220, alignment: .leading)
                    ColumnHeader("Kind").frame(width: 110, alignment: .leading)
                    ColumnHeader("Updated").frame(width: 130, alignment: .leading)
                    ColumnHeader("Last used").frame(maxWidth: .infinity, alignment: .leading)
                    Spacer().frame(width: 64)
                }
                .padding(.horizontal, BrahmaTheme.spaceS)
                .frame(height: BrahmaTheme.denseRowHeight)
                .background(BrahmaTheme.bg3)
                Hairline()
                if settings.secrets.isEmpty {
                    MonoEmptyState("No secrets", detail: "Values live in the vault; agents only ever see test keys, as environment variables.")
                        .frame(height: 80)
                }
                ForEach(Array(settings.secrets.enumerated()), id: \.element.id) { index, secret in
                    HStack(spacing: BrahmaTheme.spaceS) {
                        Text(shown: gate.line(secret.name)).font(BrahmaTheme.mono).foregroundStyle(BrahmaTheme.text0).frame(width: 220, alignment: .leading)
                        StatusChip(label: secret.isTest ? "Test key" : "Engine-held", color: secret.isTest ? BrahmaTheme.warning : BrahmaTheme.text2)
                            .frame(width: 110, alignment: .leading)
                        Text(shown: stamp(secret.updatedAt)).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text1).frame(width: 130, alignment: .leading)
                        Text(shown: secret.lastUsedAt.map(stamp) ?? .engine("never")).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Remove") { confirmRemove = secret.name }.buttonStyle(.brahma).frame(width: 64, alignment: .trailing)
                    }
                    .tableRow(index: index)
                }
                VStack(alignment: .leading, spacing: BrahmaTheme.spaceXS) {
                    Text(shown: EngineLabels.testKeyCaption).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2)
                    ErrorLine(error: settings.shownError(gate: gate))
                }
                .padding(BrahmaTheme.panelPadding)
            }
        })
        .sheet(isPresented: $showSheet) {
            SecretSheet(gate: gate) { form in
                await settings.addSecret(form) ? nil : (settings.shownError(gate: gate) ?? .engine("Not stored."))
            }
                .background(BrahmaTheme.bg1)
                .preferredColorScheme(.dark)
        }
        .alert("Remove this secret?", isPresented: Binding(get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } }),
               presenting: confirmRemove) { name in
            Button("Remove", role: .destructive) { Task { await settings.removeSecret(name: name) } }
            Button("Cancel", role: .cancel) {}
        } message: { name in
            Text(shown: gate.line("Remove \(name)? The value leaves the vault. Agents that were given it as a test key lose it from their next turn.", max: 400))
        }
    }

    private func stamp(_ date: Date) -> Shown {
        Shown.engine("\(date, pattern: "yyyy-MM-dd HH:mm", timeZone: settings.timeZone)")
    }
}

// MARK: - Notifications

private struct NotificationsPanel: View {
    let settings: SettingsModel

    private func setPushDetail(_ detail: PushDetail) { Task { _ = await settings.setPushDetail(detail) } }
    /// Plan G11: the company's gate, for the model's refusals.
    let gate: DisplayGate
    @State private var draft = OwnerPrefs.defaults
    @State private var loadedFrom: OwnerPrefs?
    /// Ruling G-R15: the ntfy topic and server, prefilled from the stored prefs through the gate.
    @State private var ntfy = PushNtfyForm()
    @State private var ntfyOpened = PushNtfyForm()
    /// The engine's notice when a gate change redacted or locked a field mid-edit.
    @State private var ntfyNotice: Shown?
    @State private var token = ""
    @State private var appToken = ""
    @State private var userKey = ""
    @State private var provider: PushProvider?

    var body: some View {
        Panel(title: "Notifications", accessory: {
            if settings.prefs.pushProvider != nil { StatusChip(label: "Phone alerts on", color: BrahmaTheme.running) }
        }, content: {
            VStack(alignment: .leading, spacing: BrahmaTheme.spaceM) {
                Toggle(isOn: $draft.notificationsEnabled) {
                    Text(verbatim: "Desktop banners for asks and notices").font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text0)
                }
                .toggleStyle(.switch).tint(BrahmaTheme.accent).controlSize(.small)
                // Plan O Task O7 (spec §6.2, N7): opt-in, off by default; written at once under the owner's principal.
                Toggle(isOn: Binding(get: { settings.decideFromNotifications },
                                     set: { on in Task { await settings.setDecideFromNotifications(on) } })) {
                    Text(verbatim: "Decide from notifications").font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text0)
                }
                .toggleStyle(.switch).tint(BrahmaTheme.accent).controlSize(.small)
                Text(verbatim: "For every company: Approve and Deny on a banner only for a plain decision that says it can be undone, isn't high risk, and whose banner shows all of it (no proposal, stakes, options or document). Anything else opens in Brahma. macOS asks you to unlock the Mac first. Brahma's approvals come only from the Brahma app icon.")
                    .font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: BrahmaTheme.spaceM) {
                    Toggle(isOn: $draft.quietEnabled) {
                        Text(verbatim: "Quiet hours").font(BrahmaTheme.body).foregroundStyle(BrahmaTheme.text0)
                    }
                    .toggleStyle(.switch).tint(BrahmaTheme.accent).controlSize(.small)
                    timeField("From", $draft.quietStart)
                    timeField("To", $draft.quietEnd)
                    Spacer()
                    timeField("Digest at", $draft.digestTime)
                }
                Text(verbatim: "Times are HH:MM in your time zone. Urgent asks break through quiet hours; the rest wait and collapse into one banner.")
                    .font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Save") { let p = draft; Task { if await settings.savePrefs(p) { loadedFrom = settings.prefs } } }
                        .buttonStyle(.brahmaPrimary).disabled(draft == settings.prefs)
                    if draft != settings.prefs { Button("Revert") { draft = settings.prefs }.buttonStyle(.brahma) }
                    if let message = settings.shownMessage(gate: gate) { GatedText(message).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.success) }
                }
                Hairline()
                CapsLabel("Phone alerts")
                HStack(spacing: BrahmaTheme.spaceM) {
                    Segmented(options: [(Optional<PushProvider>.none, "Off" as StaticString), (.ntfy, "ntfy"), (.pushover, "Pushover")],
                              selection: provider, label: "Phone alert provider") { provider = $0 }
                    CapsLabel("Detail")
                    Segmented(options: PushDetail.allCases.map { ($0, $0.segmentTitle) as (PushDetail, StaticString) }, selection: settings.prefs.pushDetail,
                              label: "Push detail", select: setPushDetail)
                }
                switch provider {
                case .ntfy:
                    HStack(spacing: BrahmaTheme.spaceS) {
                        TextField("Topic", text: $ntfy.topic, prompt: Text(verbatim: "topic")).brahmaField().frame(width: 180)
                            .disabled(!gate.isRead || ntfy.lockedFields.contains(.topic))
                        TextField("Server", text: $ntfy.server, prompt: Text(shown: gate.line(OwnerPrefs.defaultPushServer))).brahmaField()
                            .disabled(!gate.isRead || ntfy.lockedFields.contains(.server))
                        SecureField("Token", text: $token, prompt: Text(verbatim: "token (optional)")).brahmaField().frame(width: 160)
                        Button("Save") { let (f, k) = (ntfy, token); Task { if await settings.setPushNtfy(f, token: k) { token = "" } } }
                            .buttonStyle(.brahmaPrimary)
                            .disabled(!gate.isRead || ntfy.topic.trimmingCharacters(in: .whitespaces).isEmpty
                                      || ntfy.saveRefusal(opened: ntfyOpened, gate: gate) != nil)
                    }
                    if !gate.isRead { Text(shown: EngineLabels.editingPaused).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.warning) }
                    else if let notice = ntfyNotice {
                        Text(shown: notice).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.warning).fixedSize(horizontal: false, vertical: true)
                    }
                    if let refusal = ntfy.saveRefusal(opened: ntfyOpened, gate: gate) {
                        GatedText(refusal).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.warning)
                    }
                case .pushover:
                    HStack(spacing: BrahmaTheme.spaceS) {
                        SecureField("App token", text: $appToken, prompt: Text(verbatim: "app token")).brahmaField()
                        SecureField("User key", text: $userKey, prompt: Text(verbatim: "user key")).brahmaField()
                        Button("Save") { let (a, u) = (appToken, userKey); Task { if await settings.setPushover(appToken: a, userKey: u) { appToken = ""; userKey = "" } } }
                            .buttonStyle(.brahmaPrimary).disabled(appToken.isEmpty || userKey.isEmpty)
                    }
                case nil:
                    if settings.prefs.pushProvider != nil {
                        Button("Turn phone alerts off") { Task { await settings.turnPushOff() } }.buttonStyle(.brahma)
                    }
                }
                HStack(spacing: BrahmaTheme.spaceS) {
                    Button("Send test") { Task { await settings.sendTestPush() } }.buttonStyle(.brahma).disabled(settings.prefs.pushProvider == nil)
                    Text(verbatim: "counts: engine text only · titles: each ask's own title, flattened and redacted. Tokens go to the vault.")
                        .font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2).lineLimit(2)
                }
                ErrorLine(error: settings.shownError(gate: gate))
            }
        })
        .onChange(of: settings.prefs, initial: true) { _, prefs in
            if loadedFrom != prefs { draft = prefs; loadedFrom = prefs }
            provider = prefs.pushProvider
            ntfy = PushNtfyForm(prefs, gate: gate)
            ntfyOpened = ntfy
            ntfyNotice = nil
        }
        // Fix wave (D6): a gate change keeps typed edits; only a field that holds a value now is redacted or locked.
        // Final fix wave 2: through `gateChanged`, as Settings › Hosting; the re-gate notice is drawn, not dropped.
        .onChange(of: gate.fingerprint) {
            let change = ntfy.gateChanged(opened: ntfyOpened, reopened: PushNtfyForm(settings.prefs, gate: gate), gate: gate)
            ntfy = change.form
            ntfyOpened = change.opened
            if change.notice != nil { ntfyNotice = change.notice }
        }
    }

    private func timeField(_ label: StaticString, _ text: Binding<String>) -> some View {
        HStack(spacing: BrahmaTheme.spaceXS) {
            CapsLabel(label)
            TextField(text: text, prompt: Text(verbatim: "HH:MM")) { Text(shown: Shown.engine(label)) }.brahmaField().font(BrahmaTheme.mono).frame(width: 64)
        }
    }
}
