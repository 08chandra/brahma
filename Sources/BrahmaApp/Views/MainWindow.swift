import SwiftUI
import BrahmaAppModel

struct MainWindow: View {
    let delegate: AppDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            switch delegate.boot {
            case .success(let booted)?:
                Shell(model: booted.model, resume: { delegate.resumeAfterStop(booted.model) })
            case .failure(let error)?:
                StartupErrorView(error: error)
            case nil:
                BootProgressView(boot: delegate.bootBox.storeBoot)
            }
        }
        .frame(minWidth: 900, minHeight: 600)
        .background(BrahmaTheme.bg0)
        .preferredColorScheme(.dark)
        .onAppear {
            delegate.openMainWindow = { openWindow(id: "main") }
            delegate.openMapWindow = { openWindow(id: AgentMapPanel.windowId) }
        }
    }
}

/// Top bar across the window; below it rail | sidebar | detail, all on solid backgrounds (no vibrancy).
private struct Shell: View {
    @Bindable var model: AppModel
    let resume: () -> Void
    @State private var sidebarWidth: CGFloat = 220
    /// The plan-tier alert is shown once per reported mismatch; "Not now" hides it until the text changes.
    @State private var dismissedPlanAlert: Shown?

    var body: some View {
        // Plan G12a: leaf views without the model read the selected company's gate from here (`\.displayGate`).
        shell.environment(\.displayGate, model.companyGate)
    }

    private var shell: some View {
        VStack(spacing: 0) {
            TopBar(model: model)
            HStack(spacing: 0) {
                CompanyRail(model: model).frame(width: BrahmaTheme.railWidth)
                Hairline(axis: .vertical)
                Sidebar(model: model).frame(width: sidebarWidth)
                SplitDivider(width: $sidebarWidth, range: 180...320)
                VStack(spacing: 0) {
                    EngineBanner(engine: model.engine?.status, engineFailure: model.shownEngineFailure,
                                 engineSuspension: model.shownEngineSuspension,
                                 recheckEngine: { Task { await model.recheckEngine() } },
                                 startEngine: { Task { await model.engine?.startService() } },
                                 openEngineSettings: { model.select(.settingsEngine) },
                                 notice: model.shownBannerNotice,
                                 hold: model.shownHoldBanner,
                                 canRetryHold: model.canRetryEngine, retryHold: { Task { await model.retryEngine() } },
                                 secrets: model.shownSecretsBanner, loadSecrets: { Task { await model.loadSecrets() } },
                                 sandbox: model.shownSandboxBanner, openInbox: { model.select(.inbox) },
                                 stopped: model.shownStopBanner, resume: resume)
                    DetailView(model: model)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
                .background(BrahmaTheme.bg0)
            }
        }
        .background(BrahmaTheme.bg0)
        .ignoresSafeArea(.container, edges: .top)
        // Plan C C7a: the ⌘K palette over any view, and the sheets the ref actions open (Share to…, Quote, Purge).
        .showPaletteHost(model: model)
        .refActionHost(model: model)
        // Plan G9: the company's name through its observed gate.
        .navigationTitle(shown: model.shownCompanyName)
        .sheet(item: $model.presentedSheet) { sheet in
            Group {
                switch sheet {
                case .newCompany: NewCompanySheet(model: model)
                case .hire: HireSheet(model: model)
                case .newItem: ItemEditorSheet(model: model)
                case .vacancy(let managerHandle): VacancySheet(model: model, managerHandle: managerHandle)
                case .fillVacancy(let handle): FillVacancySheet(model: model, handle: handle)
                case .mergeSettings: MergeSettingsSheet(model: model)
                case .replayExport(let key): ReplayExportSheet(model: model) { await model.makeExportModel(itemKey: key) }  // Plan O Task O10
                case .replayExportWeek: ReplayExportSheet(model: model) { await model.makeWeekExportModel() }
                }
            }
            .background(BrahmaTheme.bg1)
            .preferredColorScheme(.dark)
        }
        .alert("Confirm your Claude plan", isPresented: Binding(
            get: { model.shownPlanMismatchAlert != nil && model.shownPlanMismatchAlert != dismissedPlanAlert && model.shownError == nil },
            set: { if !$0 { dismissedPlanAlert = model.shownPlanMismatchAlert } }
        )) {
            Button("Use the reported plan") { Task { await model.confirmReportedPlan() } }
            Button("Not now", role: .cancel) {}
        } message: {
            Text(shown: model.shownPlanMismatchAlert ?? .empty)
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { model.shownError != nil },
            set: { if !$0 { model.dismissError() } }
        )) {
            Button("OK") { model.dismissError() }
        } message: {
            Text(shown: model.shownError ?? .empty)
        }
    }
}
