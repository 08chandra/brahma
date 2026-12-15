import Foundation
import BrahmaCore

/// The span-producing half of `InvisibleMarkers` (the type itself is in `BrahmaCore/Safety` since Plan O Task O8): spans for
/// `CodeView` and `DiffView`.
extension InvisibleMarkers {
    /// `line` as spans: runs of visible text (`hidden = false`, kind `.plain`) and one marker span per hidden character.
    public static func mark(_ line: String) -> (spans: [CodeSpan], hasHidden: Bool) {
        var spans: [CodeSpan] = []
        var hasHidden = false
        for span in split(line, kind: .plain) {
            if span.hidden { hasHidden = true }
            spans.append(span)
        }
        return (spans, hasHidden)
    }

    /// `text` split into visible runs and marker spans, every span of `kind`.
    static func split(_ text: String, kind: TokenKind) -> [CodeSpan] {
        var out: [CodeSpan] = []
        var run = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if isHidden(scalar) {
                if !run.isEmpty { out.append(CodeSpan(text: String(run), kind: kind, hidden: false)); run = String.UnicodeScalarView() }
                out.append(CodeSpan(text: marker(scalar), kind: kind, hidden: true))
            } else {
                run.append(scalar)
            }
        }
        if !run.isEmpty { out.append(CodeSpan(text: String(run), kind: kind, hidden: false)) }
        return out
    }
}
