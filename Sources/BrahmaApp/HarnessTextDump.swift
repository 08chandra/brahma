import AppKit
import ApplicationServices
import Foundation
import BrahmaAppModel

/// Plan G13 (`--ui-text-dump <file>`): what a red-team run reads besides the PNG. One string per line:
/// - every label, value, title, help (tooltip) and toolTip in the accessibility trees of the app's visible windows (the
///   given window first, with its sheet), walked in process;
/// - `NOTICE` lines: the title and body of every notice `deliverNotices()` hands a recording poster (which reports each as
///   failed, so nothing is marked delivered and every run of a reused home records the same notices);
/// - `PASTEBOARD` lines: the general pasteboard's text after Select All + Copy on the window (the owner's pasteboard is
///   restored afterwards).
@MainActor
enum TextDump {
    /// Stops a runaway tree (a huge list) from stalling the harness.
    static let maxElements = 50_000

    static func write(to url: URL, window: NSWindow, model: AppModel) async {
        var lines: [String] = []
        var windows = [window] + (window.attachedSheet.map { [$0] } ?? [])
        windows += NSApp.windows.filter { $0.isVisible && !windows.contains($0) }
        // SwiftUI builds its accessibility elements once something asks for them: a first walk asks, the second reads.
        var warm: [String] = [], warmSeen = Set<ObjectIdentifier>(), warmBudget = maxElements
        for w in windows { walk(w, into: &warm, seen: &warmSeen, budget: &warmBudget) }
        try? await Task.sleep(for: .seconds(1.5))
        var seen = Set<ObjectIdentifier>()
        var budget = maxElements
        for w in windows {
            lines.append("WINDOW \(w.title)")
            walk(w, into: &lines, seen: &seen, budget: &budget)
        }
        lines += axLines()
        lines += await notices(model: model)
        lines += copyAll(window: window)
        let text = lines.joined(separator: "\n") + "\n"
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            print("TEXT DUMP \(url.path) lines=\(lines.count) elements=\(maxElements - budget)")
        } catch {
            print("TEXT DUMP FAIL \(error)")
        }
        fflush(stdout)
    }

    private static func walk(_ element: Any, into lines: inout [String], seen: inout Set<ObjectIdentifier>, budget: inout Int) {
        guard budget > 0, let object = element as? NSObject, seen.insert(ObjectIdentifier(object)).inserted else { return }
        budget -= 1
        if let e = object as? NSAccessibilityProtocol {
            let strings: [String?] = [e.accessibilityLabel(), e.accessibilityTitle(), e.accessibilityHelp(), e.accessibilityPlaceholderValue()]
            for case let s? in strings where !s.isEmpty { lines.append(s) }
            if let value = e.accessibilityValue() { append(value, to: &lines) }
            if let children = e.accessibilityChildren() {
                for child in children { walk(child, into: &lines, seen: &seen, budget: &budget) }
            }
        }
        if let view = object as? NSView {
            if let tip = view.toolTip, !tip.isEmpty { lines.append(tip) }
            // Views the accessibility tree hides (an ignored container) still hold text a screen draws.
            for sub in view.subviews { walk(sub, into: &lines, seen: &seen, budget: &budget) }
        }
        if let window = object as? NSWindow, let content = window.contentView {
            walk(content.superview ?? content, into: &lines, seen: &seen, budget: &budget)
        }
    }

    /// The same strings through the AX API against this process (what VoiceOver reads); nothing when AX is not trusted.
    private static func axLines() -> [String] {
        var out: [String] = []
        var count = 0
        func string(_ e: AXUIElement, _ attr: String) -> String? {
            var v: CFTypeRef?
            guard AXUIElementCopyAttributeValue(e, attr as CFString, &v) == .success, let v else { return nil }
            if let s = v as? String { return s }
            if let a = v as? NSAttributedString { return a.string }
            return nil
        }
        func visit(_ e: AXUIElement, depth: Int) {
            guard count < maxElements, depth < 200 else { return }
            count += 1
            for attr in [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXPlaceholderValueAttribute] {
                if let s = string(e, attr as String), !s.isEmpty { out.append(s) }
            }
            var kids: CFTypeRef?
            guard AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &kids) == .success,
                  let list = kids as? [AXUIElement] else { return }
            for k in list { visit(k, depth: depth + 1) }
        }
        visit(AXUIElementCreateApplication(getpid()), depth: 0)
        return ["AX elements=\(count)"] + out
    }

    private static func append(_ value: Any, to lines: inout [String]) {
        switch value {
        case let s as String: if !s.isEmpty { lines.append(s) }
        case let a as NSAttributedString: if a.length > 0 { lines.append(a.string) }
        case let u as URL: lines.append(u.absoluteString)
        default: break
        }
    }

    /// The notices `deliverNotices()` would post now, through a poster that records them.
    private static func notices(model: AppModel) async -> [String] {
        let previous = model.poster
        let recorder = RecordingPoster()
        model.poster = recorder
        await model.deliverNotices()
        model.poster = previous
        return recorder.posted.flatMap { ["NOTICE \($0.title.text)", "NOTICE \($0.body.text)"] }
    }

    /// Select All + Copy on `window`; the pasteboard's text, then the owner's pasteboard put back.
    private static func copyAll(window: NSWindow) -> [String] {
        let board = NSPasteboard.general
        let saved: [NSPasteboardItem] = (board.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types { if let data = item.data(forType: type) { copy.setData(data, forType: type) } }
            return copy
        }
        board.clearContents()
        let responder: NSResponder = window.firstResponder ?? window
        _ = responder.tryToPerform(#selector(NSText.selectAll(_:)), with: nil)
        _ = responder.tryToPerform(#selector(NSText.copy(_:)), with: nil)
        let copied = board.string(forType: .string)
        board.clearContents()
        if !saved.isEmpty { board.writeObjects(saved) }
        return ["PASTEBOARD \(copied ?? "")"]
    }
}

/// A poster that keeps what it is handed and reports every post as failed (nothing is marked delivered).
@MainActor
final class RecordingPoster: NotificationPosting {
    private(set) var posted: [GatedNotice] = []
    var canPost: Bool { true }
    func post(_ notice: GatedNotice) async -> Bool {
        posted.append(notice)
        return false
    }
}
