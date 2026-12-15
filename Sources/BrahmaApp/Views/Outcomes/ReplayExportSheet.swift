import SwiftUI
import WebKit
import AppKit
import BrahmaCore
import BrahmaAppModel

/// Plan O Task O10 (spec §6.4.3): Export replay… for one item, or for this week (the Results strip's Shipped tile). The preview draws the exact bytes that would be saved, in a web
/// view with scripts off, a non-persistent data store and a content rule list that blocks every load (the document's own CSP
/// blocks them too). The manifest counts are engine text. Save asks where through `NSSavePanel`, then the core write path
/// refuses a workspace or the data home, an existing file or a symbolic link; a refusal shows here and nothing is written.
struct ReplayExportSheet: View {
    let model: AppModel
    /// Makes the model of what is exported, with the company's gate fresh.
    let make: () async -> ExportModel
    @State private var export: ExportModel?
    @State private var rules: WKContentRuleList?
    @State private var rulesFailed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelHeader(title: "Export replay")
            HStack(alignment: .top, spacing: 0) {
                side.frame(width: 240, alignment: .topLeading).padding(BrahmaTheme.spaceM)
                Hairline(axis: .vertical)
                preview.frame(minWidth: 420, minHeight: 360)
            }
            Hairline()
            HStack(spacing: BrahmaTheme.spaceS) {
                if let saved = export?.shownSavedName {
                    Text(shown: saved).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text1)
                }
                Spacer()
                Button("Cancel") { model.presentedSheet = nil }
                    .buttonStyle(.brahma)
                    .keyboardShortcut(.cancelAction)
                Button("Save…") { save() }
                    .buttonStyle(.brahmaPrimary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(export?.html == nil || export?.isBuilding == true)
            }
            .padding(BrahmaTheme.spaceM)
            .background(BrahmaTheme.bg2)
        }
        .frame(width: 720)
        .background(BrahmaTheme.bg1)
        .task {
            if rules == nil {
                do { rules = try await Self.compile() } catch { rulesFailed = true }
            }
            if export == nil {
                let m = await make()
                export = m
                await m.rebuild()
            }
        }
    }

    @ViewBuilder private var side: some View {
        VStack(alignment: .leading, spacing: BrahmaTheme.spaceS) {
            if let export {
                Text(shown: export.shownSubject.label).font(BrahmaTheme.label).tracking(BrahmaTheme.labelTracking)
                    .foregroundStyle(BrahmaTheme.text2)
                Text(shown: export.shownSubject.value).font(BrahmaTheme.mono).foregroundStyle(BrahmaTheme.text0)
                Toggle("Include comments", isOn: Binding(get: { export.includeComments }, set: { on in
                    export.includeComments = on
                    Task { await export.rebuild() }
                }))
                .toggleStyle(.checkbox)
                Toggle("Keep production host", isOn: Binding(get: { export.keepURL }, set: { on in
                    export.keepURL = on
                    Task { await export.rebuild() }
                }))
                .toggleStyle(.checkbox)
                Hairline()
                CapsLabel("Redacted")
                ForEach(Array(export.shownCounts.enumerated()), id: \.offset) { _, row in
                    HStack {
                        Text(shown: row.label).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text1)
                        Spacer()
                        Text(shown: row.count).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text0)
                    }
                }
                Text(shown: export.shownSummary).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2)
                Text(verbatim: "Tool calls, transcripts, memory, resources and handbook text are never included.")
                    .font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.text2).fixedSize(horizontal: false, vertical: true)
                if let refusal = export.shownRefusal {
                    Text(shown: refusal).font(BrahmaTheme.monoSmall).foregroundStyle(BrahmaTheme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var preview: some View {
        ZStack {
            BrahmaTheme.bg0
            if rulesFailed {
                MonoEmptyState("PREVIEW NOT SHOWN", detail: "The preview's content rules did not compile.")
            } else if let rules, let html = export?.html {
                ReplayPreviewWebView(html: html, rules: rules)
                    .accessibilityLabel("Export preview: the exact file that would be saved")
            } else if export?.isBuilding == true {
                CapsLabel("Building…")
            } else if export?.shownRefusal != nil {
                MonoEmptyState("NOTHING TO PREVIEW", detail: "The export was refused; nothing was written.")
            }
        }
        .clipped()
    }

    private func save() {
        guard let export else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.html]
        panel.nameFieldStringValue = export.suggestedFileName.text
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await export.save(to: url) }
    }

    /// Every subresource load blocked: the preview is one in-memory document (its own top-level load is the only one the
    /// navigation policy allows; a rule on `document` would block that too).
    static let blockAllRules = #"[{"trigger":{"url-filter":".*","resource-type":["image","style-sheet","script","font","raw","svg-document","media","popup","ping","fetch","websocket","other"]},"action":{"type":"block"}},{"trigger":{"url-filter":".*","load-type":["third-party"]},"action":{"type":"block"}}]"#

    @MainActor private static func compile() async throws -> WKContentRuleList {
        guard let store = WKContentRuleListStore.default() else { throw WorkError.invalid("no content rule list store") }
        guard let list = try await store.compileContentRuleList(forIdentifier: "brahma.replay-export.block-loads.v2",
                                                                 encodedContentRuleList: blockAllRules) else {
            throw WorkError.invalid("no content rule list")
        }
        return list
    }
}

/// The preview: scripts off, nothing persisted, every load blocked, no navigation, no windows.
private struct ReplayPreviewWebView: NSViewRepresentable {
    let html: Data
    let rules: WKContentRuleList

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> QuietWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.preferences.isFraudulentWebsiteWarningEnabled = false
        _ = WebRTCGuard.disable(config.preferences)
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let content = WKUserContentController()
        content.add(rules)
        config.userContentController = content
        let view = QuietWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.allowsBackForwardNavigationGestures = false
        context.coordinator.load(html, into: view)
        return view
    }

    func updateNSView(_ view: QuietWebView, context: Context) { context.coordinator.load(html, into: view) }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        private var loaded: Data?
        /// The document's base: `about:blank`, so nothing it names resolves to a file or a host.
        static let blank = URL(string: "about:blank")

        func load(_ html: Data, into view: WKWebView) {
            guard loaded != html, let blank = Self.blank else { return }
            loaded = html
            view.load(html, mimeType: "text/html", characterEncodingName: "utf-8", baseURL: blank)
        }

        /// Only the document itself; a link click goes nowhere.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            decisionHandler(action.navigationType == .other && action.request.url?.scheme == "about" ? .allow : .cancel)
        }

        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? { nil }
    }
}
