import SwiftUI
import WebKit
import BrahmaCore
import BrahmaAppModel

/// The embedded page of a preview surface or the live site (L-2): a `WKWebView` over a non-persistent data store, inside an
/// `AgentBuiltFrame`, sized by the viewport preset. It loads `WebPreviewInput.url` (surface) or `.liveURL` (live) for the
/// owner's `path`, navigates only where `PreviewNavigationPolicy.allowsWeb` passes, opens no windows and never takes
/// keyboard focus by itself. `reloadKey` changes (surface commit, live release, path, viewport) reload the page.
/// Every load the page makes is held to the origin of the URL it loads (`PreviewGuards`: a content rule list plus a meta
/// CSP), and WebRTC is off (`WebRTCGuard`, final review I1: STUN/TURN never passes either); when any of those can't be
/// prepared, no web view is made (fail closed).
/// Ruling G-R14 (Plan G13b): WebKit never loads the page itself. It loads `brahma-http(s)://…` (`WebPreviewScheme`), and
/// every load, subresources, fetch and XHR included, goes to `GatedSchemeHandler`, which fetches it upstream and hands it on
/// only after `WebPreviewFetcher` scanned the request URL, the response headers and the whole body with the company's gate.
/// A hit delivers nothing and the pane shows `EngineLabels.webPreviewWithheld` (engine text) and records an activity line.
/// The tab always carries `EngineLabels.webPreviewLiveLabel`: text a page's scripts build at run time is the residual.
struct WebPreviewView: View {
    /// Plan G12a: the company's gate (from the window's root), for the engine's refusals (they can quote a path).
    @Environment(\.displayGate) private var gate
    let url: URL
    let origin: URL
    var path = "/"
    var viewport: PreviewViewport = .desktop
    /// Plan G12a: the builder as the company's gate drew it.
    let builtBy: Shown
    /// Anything that must reload the page when it changes (the surface's commit, the live release ref).
    var reloadKey = ""
    /// Ruling G-R14: records the activity line when a response is withheld (once per load).
    var recordWithheld: @MainActor (WebPreviewWithheld) -> Void = { _ in }
    @State private var blockedHost: String?
    /// Ruling G-R14: set when a response of this load was withheld; the web view is gone until the page is loaded again.
    @State private var withheld: WebPreviewWithheld?
    /// The guards prepared for `guardsOrigin`; nil while preparing.
    @State private var guards: PreviewGuardState<WKContentRuleList>?
    @State private var guardsOrigin: String?

    private var target: Result<URL, WorkError> {
        do {
            if url.port != nil, LoopbackURL.isLoopback(host: url.host ?? "") {
                return .success(try WebPreviewInput.url(origin: origin, path: path, port: url.port!))
            }
            return .success(try WebPreviewInput.liveURL(origin: origin, path: path))
        } catch let e as WorkError {
            return .failure(e)
        } catch {
            return .failure(.invalid("\(error)"))
        }
    }

    /// What reloads the page and clears a withheld notice: the load, the reload key and the gate (a value stored later
    /// reloads the page through the new gate).
    private var loadIdentity: String { "\(url.absoluteString)|\(origin.absoluteString)|\(path)|\(reloadKey)|\(gate.fingerprint)" }

    var body: some View {
        AgentBuiltFrame(label: builtBy) {
            VStack(spacing: 0) {
                liveLabel
                ZStack(alignment: .top) {
                    BrahmaTheme.bg0
                    if let withheld {
                        MonoEmptyState(withheld == .tooLarge ? EngineLabels.webPreviewTooLarge : EngineLabels.webPreviewWithheld)
                    } else {
                        switch target {
                        case .failure(let e):
                            MonoEmptyState("INVALID PREVIEW PATH", detail: gate.line(e.message, max: 400))
                        case .success(let load):
                            guarded(load)
                        }
                    }
                if let blockedHost {
                    StatusChip(label: gate.line("BLOCKED NAVIGATION TO " + blockedHost.uppercased()), color: BrahmaTheme.warning)
                        .padding(BrahmaTheme.spaceS)
                        .transition(.opacity)
                        .task(id: blockedHost) {
                            try? await Task.sleep(for: .seconds(3))
                            withAnimation(BrahmaTheme.medium) { self.blockedHost = nil }
                        }
                    }
                }
                .clipped()
            }
        }
        .onChange(of: loadIdentity) { withheld = nil }
    }

    /// Ruling G-R14 (4): the residual, always on the tab, drawn by the app outside the web view (engine text).
    private var liveLabel: some View {
        HStack(spacing: 6) {
            GatedText(EngineLabels.webPreviewLiveLabel)
                .font(BrahmaTheme.monoTiny)
                .foregroundStyle(BrahmaTheme.text2)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, BrahmaTheme.spaceS)
        .padding(.vertical, 2)
        .background(BrahmaTheme.bg1)
    }

    /// The first withheld response of a load: the notice replaces the page, and one activity line is recorded.
    private func didWithhold(_ reason: WebPreviewWithheld) {
        guard withheld == nil else { return }
        withheld = reason
        recordWithheld(reason)
    }

    /// The web view only once the guards for the loaded URL's own origin are ready (not the engine's `resolvedURL`, which may
    /// say `localhost` while the load is `127.0.0.1`); an error state, and no web view, when they fail.
    @ViewBuilder private func guarded(_ load: URL) -> some View {
        let loadOrigin = try? PreviewGuards.origin(of: load)
        let key = loadOrigin?.absoluteString ?? "invalid"
        Group {
            switch guardsOrigin == key ? guards : nil {
            case .ready(let rules, let csp)?:
                if let loadOrigin { viewportBody(load, origin: loadOrigin, rules: rules, csp: csp).id(key) }
            case .failed(let message)?:
                MonoEmptyState("PREVIEW NOT SHOWN", detail: gate.line(message, max: 400))
            case nil:
                Color.clear
            }
        }
        .task(id: key) {
            guards = nil
            guardsOrigin = key
            guard let loadOrigin else {
                guards = .failed("The preview's address can't be guarded, so it isn't shown.")
                return
            }
            let prepared = await PreviewGuards.prepare(origin: loadOrigin, gated: true) { id, json in
                try await Self.compile(id, json)
            }
            if guardsOrigin == key { guards = prepared.requiringWebRTCOff(WebRTCGuard.disable(WKPreferences())) }
        }
    }

    @MainActor private static func compile(_ id: String, _ json: String) async throws -> WKContentRuleList {
        guard let store = WKContentRuleListStore.default() else { throw WorkError.invalid("no content rule list store") }
        guard let list = try await store.compileContentRuleList(forIdentifier: id, encodedContentRuleList: json) else {
            throw WorkError.invalid("no content rule list")
        }
        return list
    }

    /// Non-desktop viewports: the web view's frame is the preset scaled down to fit (never up), and WebKit's `pageZoom`
    /// renders the page at that scale, so the page's layout viewport stays the preset (no SwiftUI transform over an
    /// AppKit view, whose hit-testing and clipping are unreliable). Clipped to its frame.
    @ViewBuilder private func viewportBody(_ load: URL, origin: URL, rules: WKContentRuleList, csp: String) -> some View {
        if let size = viewport.size {
            GeometryReader { geo in
                let w = CGFloat(size.width), h = CGFloat(size.height)
                let scale = max(0.1, min(1, geo.size.width / w, geo.size.height / h))
                web(load, origin: origin, rules: rules, csp: csp, zoom: scale)
                    .frame(width: (w * scale).rounded(), height: (h * scale).rounded())
                    .clipped()
                    .overlay {
                        if viewport == .iphone {
                            RoundedRectangle(cornerRadius: BrahmaTheme.radiusLarge).strokeBorder(BrahmaTheme.lineStrong, lineWidth: 1)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .clipped()
        } else {
            web(load, origin: origin, rules: rules, csp: csp, zoom: 1)
        }
    }

    @ViewBuilder private func web(_ load: URL, origin: URL, rules: WKContentRuleList, csp: String, zoom: CGFloat) -> some View {
        if let gated = WebPreviewScheme.gated(load) {
            LoopbackWebView(url: gated, origin: origin, rules: rules, cspScript: csp, zoom: zoom, reloadKey: reloadKey + "|" + gate.fingerprint,
                            gate: gate, onWithheld: { didWithhold($0) }) { host in
                withAnimation(BrahmaTheme.fast) { blockedHost = host }
            }
        } else {
            MonoEmptyState("PREVIEW NOT SHOWN", detail: "This preview's address can't be loaded through the engine.")
        }
    }
}

// MARK: - WKWebView host

/// The AppKit side: a focus-refusing `WKWebView`, same-origin navigation only, no new windows. Made only with the
/// origin's compiled content rule list and the CSP user script installed; it has no script message handlers.
/// Ruling G-R14: `url` is the gated URL, and both gated schemes go to the view's `GatedSchemeHandler`: nothing reaches WebKit
/// that the engine did not fetch and scan.
private struct LoopbackWebView: NSViewRepresentable {
    let url: URL
    let origin: URL
    let rules: WKContentRuleList
    let cspScript: String
    let zoom: CGFloat
    let reloadKey: String
    let gate: DisplayGate
    let onWithheld: @MainActor (WebPreviewWithheld) -> Void
    let onBlocked: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(origin: origin, onBlocked: onBlocked,
                    handler: GatedSchemeHandler(fetcher: WebPreviewFetcher(origin: origin, transport: URLSessionWebPreviewTransport(origin: origin)),
                                                gate: gate, onWithheld: onWithheld))
    }

    func makeNSView(context: Context) -> QuietWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.preferences.isFraudulentWebsiteWarningEnabled = false
        // WebRTC off (final review I1); the view is made only after the same probe passed (`requiringWebRTCOff`), and should
        // this configuration still refuse, the page gets no scripts rather than a peer connection.
        if !WebRTCGuard.disable(config.preferences) { config.defaultWebpagePreferences.allowsContentJavaScript = false }
        let content = WKUserContentController()
        content.add(rules)
        content.addUserScript(WKUserScript(source: cspScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        config.userContentController = content
        for scheme in WebPreviewScheme.all { config.setURLSchemeHandler(context.coordinator.handler, forURLScheme: scheme) }
        let view = QuietWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.allowsBackForwardNavigationGestures = false
        view.allowsMagnification = false
        view.pageZoom = zoom
        context.coordinator.load(url, key: reloadKey, into: view)
        return view
    }

    func updateNSView(_ view: QuietWebView, context: Context) {
        context.coordinator.origin = origin
        context.coordinator.onBlocked = onBlocked
        context.coordinator.handler.gate = gate
        context.coordinator.handler.onWithheld = onWithheld
        if abs(view.pageZoom - zoom) > 0.001 { view.pageZoom = zoom }
        context.coordinator.load(url, key: reloadKey, into: view)
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var origin: URL
        var onBlocked: (String) -> Void
        let handler: GatedSchemeHandler
        private var loaded: (URL, String)?

        init(origin: URL, onBlocked: @escaping (String) -> Void, handler: GatedSchemeHandler) {
            self.origin = origin
            self.onBlocked = onBlocked
            self.handler = handler
        }

        /// Loads once per (url, key); the app never calls `makeFirstResponder` here.
        func load(_ url: URL, key: String, into view: WKWebView) {
            if let loaded, loaded.0 == url, loaded.1 == key { return }
            loaded = (url, key)
            view.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30))
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            // Ruling G-R14: a link written as the plain same-origin URL is loaded through the gated scheme instead.
            if let url = action.request.url, action.targetFrame?.isMainFrame == true,
               PreviewNavigationPolicy.allowsWeb(url, origin: origin), url.absoluteString != "about:blank",
               let gated = WebPreviewScheme.gated(url) {
                decisionHandler(.cancel)
                webView.load(URLRequest(url: gated, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30))
                return
            }
            guard let url = action.request.url, action.targetFrame != nil, PreviewNavigationPolicy.allowsGatedWeb(url, origin: origin) else {
                onBlocked(action.request.url?.host?.lowercased() ?? "unknown")
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        /// `window.open` and `target=_blank`: nothing opens.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                     windowFeatures: WKWindowFeatures) -> WKWebView? {
            onBlocked(action.request.url?.host?.lowercased() ?? "unknown")
            return nil
        }

        func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                     completionHandler: @escaping @MainActor () -> Void) { completionHandler() }

        func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
                     completionHandler: @escaping @MainActor (Bool) -> Void) { completionHandler(false) }

        func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor (String?) -> Void) { completionHandler(nil) }

        /// Camera and microphone: never (final review M5).
        func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
                     type: WKMediaCaptureType, decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) { decisionHandler(.deny) }
    }
}

// MARK: - The engine's path (Ruling G-R14)

/// Every load of the gated schemes: fetched upstream and scanned by `WebPreviewFetcher` with the company's current gate, and
/// handed to WebKit only when clean. A withheld response fails the load (nothing of it is delivered) and tells the view.
/// No user script, header or body the handler writes carries a stored value: it only passes on what the upstream sent.
@MainActor final class GatedSchemeHandler: NSObject, WKURLSchemeHandler {
    let fetcher: WebPreviewFetcher
    var gate: DisplayGate
    var onWithheld: @MainActor (WebPreviewWithheld) -> Void
    private var running: [ObjectIdentifier: Task<Void, Never>] = [:]

    init(fetcher: WebPreviewFetcher, gate: DisplayGate, onWithheld: @escaping @MainActor (WebPreviewWithheld) -> Void) {
        self.fetcher = fetcher
        self.gate = gate
        self.onWithheld = onWithheld
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        let id = ObjectIdentifier(urlSchemeTask)
        let request = urlSchemeTask.request
        let (fetcher, gate) = (self.fetcher, self.gate)
        nonisolated(unsafe) let task = urlSchemeTask
        running[id] = Task { @MainActor [weak self] in
            let outcome = await fetcher.fetch(request, gate: gate)
            // Stopped by WebKit meanwhile: the task must not be answered.
            guard let self, self.running.removeValue(forKey: id) != nil else { return }
            switch outcome {
            case .delivered(let r):
                guard let url = request.url,
                      let response = HTTPURLResponse(url: url, statusCode: r.statusCode, httpVersion: "HTTP/1.1", headerFields: r.headers) else {
                    task.didFailWithError(URLError(.badServerResponse))
                    return
                }
                task.didReceive(response)
                task.didReceive(r.body)
                task.didFinish()
            case .withheld(let reason):
                task.didFailWithError(URLError(.resourceUnavailable))
                self.onWithheld(reason)
            case .refused:
                task.didFailWithError(URLError(.cancelled))
            case .failed:
                task.didFailWithError(URLError(.cannotConnectToHost))
            }
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        running.removeValue(forKey: ObjectIdentifier(urlSchemeTask))?.cancel()
    }
}

/// A `WKWebView` that becomes first responder only through the owner's own input (`PreviewFocusGuard`): a fresh mouse-down
/// that hit-tests into it, a key event while it already holds focus, or a fresh Tab/back-tab. A page's `focus()` or
/// `autofocus` cannot take the keyboard from the composer.
final class QuietWebView: WKWebView {
    override func becomeFirstResponder() -> Bool {
        guard PreviewFocusGuard.allows(focusEvent(NSApp.currentEvent), now: ProcessInfo.processInfo.systemUptime,
                                       holdsFocus: holdsFocus) else { return false }
        return super.becomeFirstResponder()
    }

    /// The window's first responder is this view or one of its descendants.
    private var holdsFocus: Bool {
        guard let responder = window?.firstResponder as? NSView else { return false }
        return responder === self || responder.isDescendant(of: self)
    }

    private func focusEvent(_ event: NSEvent?) -> PreviewFocusEvent? {
        guard let event, let window else { return nil }
        let kind: PreviewFocusEvent.Kind
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown: kind = .mouseDown
        case .keyDown: kind = .keyDown
        case .keyUp, .flagsChanged: kind = .keyUp
        default: kind = .other
        }
        var hits = false
        if kind == .mouseDown, event.window === window, let content = window.contentView {
            let point = content.superview.map { $0.convert(event.locationInWindow, from: nil) } ?? event.locationInWindow
            if let hit = content.hitTest(point) { hits = hit === self || hit.isDescendant(of: self) }
        }
        let isKey = kind == .keyDown || kind == .keyUp
        return PreviewFocusEvent(kind: kind, timestamp: event.timestamp, inWindow: event.window === window, hitsView: hits,
                                 keyCode: isKey && event.type != .flagsChanged ? event.keyCode : 0)
    }
}
