# X9-0 — WebKit-based headless browser for walkthroughs (PRE-13)

**Retrieved:** 2026-12-17, by reading public documentation (nothing installed, downloaded or run). **Constraints from the brief and the X9 outline:** WebKit-based preferred; Brahma is Apache-2.0 and bundles nothing; the browser runs against the candidate's preview with **loopback-only** network; output is an MP4 with captions, a contact sheet, console errors and failed requests (X9 task 3). Feeds WALK-0 and the X3 toolchain registry (PRE-7 licence notes).

## Summary

**Recommendation: an engine-owned `WKWebView` (system WebKit), driven in-process, with a non-persistent data store, its traffic forced through an engine-owned loopback proxy (`WKWebsiteDataStore.proxyConfigurations`) that forwards only to the preview's port and logs every request, and a `WKContentRuleList` that blocks every non-loopback URL as a second layer.** It needs no download, no licence beyond the macOS SDK, no Node runtime and no TCC prompt (frames come from `takeSnapshot`, encoded to MP4 by AVFoundation), and the request log the proxy writes *is* the "failed requests" artifact. The cost is that Brahma writes its own small driver (navigate, click, type, wait, assert, snapshot) for the walkthrough YAML, where Playwright gives one ready-made.

**Fallback: Playwright WebKit**, fetched by the toolchain registry on owner approval (Apache-2.0 driver, LGPL/BSD WebKit, ~180 MB browser plus a Node runtime). It has the best automation API (auto-waiting, video, tracing, route interception), but it needs Node, it supports only recent macOS (WebKit dropped for macOS 13 in 1.58 and macOS 14 in 1.59), and its routing has documented gaps (service workers, redirects).

**Not suitable: `safaridriver`** (drives the owner's real Safari, never headless, one session per machine, needs `safaridriver --enable` once with admin rights, no network control). **Not on macOS: WPE/WebKitGTK `WebKitWebDriver`**, but it is the natural choice *inside the X8a Linux VM*, where the VM's network rules give OS-level loopback-only enforcement that no macOS option here gives.

**The one hard open point (probe before WALK-1):** with every macOS option, WebKit's networking runs in its own XPC process (`com.apple.WebKit.Networking`, launched by launchd, not a child of the helper), so S's Seatbelt profile on the helper is **not expected** to constrain the browser's network. Loopback-only is then enforced by WebKit configuration (proxy + rule list), not by the OS. If that is not acceptable, the walkthrough runs in the Linux VM.

## Options

| | **WKWebView, offscreen, in-process** | **Playwright WebKit** | **safaridriver (Safari WebDriver)** | **WPE WebKit / WebKitGTK + `WebKitWebDriver`** |
|---|---|---|---|---|
| What it is | System `WebKit.framework` view in a borderless offscreen `NSWindow`, in an engine or helper process | Microsoft's patched WebKit build ("derived from the latest WebKit main branch sources"), driven by the Playwright library [P1] | Apple's driver for the installed Safari; `/usr/bin/safaridriver` ships with macOS [S1] | Igalia/WebKit ports for Linux; `WPEWebDriver` / `WebKitWebDriver` are the open-source WebDriver servers [W1][W2] |
| Licence | Apple SDK system framework; nothing redistributed | Playwright: Apache-2.0 [P4]; WebKit: "portions licensed under the LGPL and BSD licenses" [K1]; Brahma would not redistribute it | proprietary, part of macOS | WebKit LGPL/BSD [K1]; distro packages |
| Download | **none** | WebKit ~180 MB (`~/Library/Caches/ms-playwright`, "a few hundred megabytes" for all browsers) [P1] + Node 22/24/26 [P3] + the `playwright` package; host overridable with `PLAYWRIGHT_WEBKIT_DOWNLOAD_HOST` [P1] | none | distro packages inside the VM image (size not checked) |
| macOS support | WebKit on every macOS Brahma targets; `isInspectable` macOS 13.3+ [A3]; `proxyConfigurations` macOS 14+ (forum/bug reports, see [A4]) | "macOS 14 (Sonoma) or later" for Playwright [P3], but WebKit support removed for macOS 13 (1.58) and **macOS 14 (1.59)** [P2]; latest 1.66 ships WebKit 27.2 [P2] | Safari 10+ [S2] | n/a (Linux guest) |
| Headless | Yes in effect (offscreen window, never ordered front); needs an AppKit run loop in the process | Yes | **No** — visible automation windows with a "glass pane" [S2]; no Apple headless mode found [S3] | Cog has a WebDriver mode [W1]; headless platform **unverified** |
| Isolation from the owner's data | `WKWebsiteDataStore.nonPersistent()` ("stores website data in memory, and doesn't write that data to disk") [A1] | fresh browser context per run | automation session "always starts from a clean slate" [S2] | fresh profile in the VM |
| Concurrency | many views per process | many contexts | "only one WebDriver session at a time can be attached" and one Safari instance [S2] | many |
| Loopback-only, in the browser | `proxyConfigurations: [ProxyConfiguration]` (Network framework) on the data store [A1] → engine proxy that forwards only to `127.0.0.1:<preview port>`; plus a `WKContentRuleList` (`url-filter` regex, `block` action, resource types including `fetch` and `websocket`) [A2] | `context.route('**', …)` abort non-loopback; `proxy` per context; `serviceWorkers: 'block'` [P5]. Caveats: service workers make requests "invisible" to routing; on redirects "the handler is called once, for the original request" [P5] | none | none needed in the browser (see next row) |
| Loopback-only, by the OS | **Not expected**: the Networking XPC process is outside the caller's Seatbelt profile (TODO probe) | **Unverified**: Playwright's WebKit build also uses WebKit's XPC processes on macOS (TODO probe whether `sandbox-exec` on the launcher reaches them) | none | **Yes**: the X8a VM's network policy |
| Automation API | Swift: `load`, `evaluateJavaScript`/`callAsyncJavaScript`, `takeSnapshot`, `createPDF`; `WKUserScript` + `WKScriptMessageHandler` to collect console and errors; Brahma writes the step runner | Playwright (Node/Python/Java/.NET): locators with auto-wait, `recordVideo` (WebM), tracing, `page.on('console' \| 'requestfailed')` | W3C WebDriver over a local HTTP server [S1]; no BiDi in Safari [S3] | W3C WebDriver; BiDi work in progress upstream (secondary source) |
| X9 artifacts | MP4: periodic `takeSnapshot` → `AVAssetWriter` (H.264, system frameworks, no ffmpeg); console: injected script; failed requests: the proxy's log (complete, below the page) | built in (video is WebM: MP4 needs a converter, e.g. ffmpeg from PRE-7) | screenshots only | screenshots; video via the VM's tools |
| Fits "nothing bundled, Apache-2.0, loopback only" | **Yes** (loopback by configuration) | Partly (download on approval; Node dependency; routing gaps) | No | Yes, inside the VM only |

## Recommended shape (for WALK-0 to confirm)

1. **Process:** a `brahma-walkthrough` mode of the helper (S's factory) that runs an `NSApplication` run loop with one offscreen `WKWebView` per walkthrough; the engine never shares the owner's cookies (non-persistent store, new store per run).
2. **Network:** the engine starts a loopback HTTP CONNECT/forward proxy bound to `127.0.0.1:<ephemeral>` that accepts only `127.0.0.1`/`::1`/`localhost` on the preview's port(s), refuses everything else, and logs method, URL, status, bytes and timing. The data store's `proxyConfigurations` points at it (a fresh store with the proxy set before first load; a WebKit bug reports that changing it on a store in use does not affect existing connections [A4]). A `WKContentRuleList` blocks `url-filter: ".*"` then `ignore-previous-rules` for `^https?://(127\.0\.0\.1|localhost|\[::1\])(:[0-9]+)?/`, so a proxy bypass still fails. Reuse the X1-0 deny-proxy pattern for the canary.
3. **Canary (fail closed):** before each recording, load a page from the preview that tries `fetch`, `<img>`, WebSocket, `navigator.sendBeacon` and a redirect to a non-loopback host, plus a DNS name that resolves to loopback; the walkthrough runs only if the proxy log shows every one refused and nothing left the machine (deny proxy on the system path, as in X1-0). Whether a proxy configured this way also carries loopback traffic, or WebKit bypasses the proxy for loopback, is a probe item.
4. **Artifacts:** snapshots at a fixed rate into `AVAssetWriter` (MP4), captions from the YAML step names, a contact sheet from the same frames, `console.*`/`error`/`unhandledrejection` via a document-start `WKUserScript`, failed requests from the proxy log.

## Sources

- [A1] Apple, `WKWebsiteDataStore` (topics include `nonPersistent()` and `proxyConfigurations: [ProxyConfiguration]`): <https://developer.apple.com/documentation/webkit/wkwebsitedatastore> (read through `developer.apple.com/tutorials/data/documentation/webkit/wkwebsitedatastore.json`)
- [A2] Apple, `WKContentRuleList` (macOS 10.13+): <https://developer.apple.com/documentation/webkit/wkcontentrulelist>; rule format, "Creating a content blocker": <https://developer.apple.com/documentation/safariservices/creating-a-content-blocker>
- [A3] Apple, `WKWebView.isInspectable` (macOS 13.3+): <https://developer.apple.com/documentation/webkit/wkwebview/isinspectable>
- [A4] `proxyConfigurations` availability and bugs (secondary): Apple Developer Forums <https://developer.apple.com/forums/thread/703964>, <https://developer.apple.com/forums/thread/830125>; WebKit bugs <https://bugs.webkit.org/show_bug.cgi?id=264307> (CONNECT proxy with TLS options crashes the network process), <https://bugs.webkit.org/show_bug.cgi?id=264309> (no `Proxy-Authorization`), <https://bugs.webkit.org/show_bug.cgi?id=316948> (changes to a store in use do not reach existing connections). Fix status not checked.
- [P1] Playwright, "Browsers": <https://playwright.dev/docs/browsers>
- [P2] Playwright, release notes (1.66 current; 1.58 and 1.59 breaking changes): <https://playwright.dev/docs/release-notes>
- [P3] Playwright, installation and system requirements: <https://playwright.dev/docs/intro>
- [P4] Playwright licence (Apache-2.0): <https://github.com/microsoft/playwright/blob/main/LICENSE>
- [P5] Playwright, "Network": <https://playwright.dev/docs/network>
- [S1] Apple, "Testing with WebDriver in Safari": <https://developer.apple.com/documentation/webkit/testing-with-webdriver-in-safari>
- [S2] Apple, "About WebDriver for Safari": <https://developer.apple.com/documentation/webkit/about-webdriver-for-safari>
- [S3] Headless Safari and BiDi status (secondary: Apple Community, web-features explorer, caniuse): <https://discussions.apple.com/thread/251837694>, <https://web-platform-dx.github.io/web-features-explorer/features/webdriver-bidi>, <https://caniuse.com/wf-webdriver-bidi>
- [K1] WebKit licensing: <https://webkit.org/licensing-webkit/>
- [W1] Cog WebDriver support: <https://igalia.github.io/cog/webdriver.html>
- [W2] `WPEWebDriver(1)`: <https://manpages.debian.org/testing/wpewebkit-driver/WPEWebDriver.1>

## Open questions

1. **OS-level enforcement (probe, X9-0 live leg):** under the helper's Seatbelt profile, does a `WKWebView` load at all (mach-lookup of the WebKit XPC services), and does the profile reach `com.apple.WebKit.Networking`? Expected: it loads and the profile does *not* reach the networking process. If so, is "loopback by WebKit configuration + canary" acceptable to the owner, or must walkthroughs run in the Linux VM (WPE) whenever `linux-vm` isolation is available?
2. Does a `proxyConfigurations` proxy carry loopback requests (needed for the request log), or does WebKit bypass the proxy for `127.0.0.1`/`localhost`? If it bypasses, the failed-request log comes from the injected script (Resource Timing, `fetch`/XHR wrappers), which misses some loads.
3. Fidelity: is the system WebKit of the owner's macOS (Safari-equivalent) the right target, versus Playwright's newer WebKit? For a "does Sign up work" gate the system engine is arguably the better match for real users on Safari.
4. Is a WebM → MP4 conversion (ffmpeg, PRE-7 licence notes) acceptable if the Playwright fallback is used, or should the fallback also record by screenshot + `AVAssetWriter`?
5. Owner decision: allow the Playwright fallback in the toolchain registry at all (Node runtime + ~180 MB download on approval), or WKWebView only?
