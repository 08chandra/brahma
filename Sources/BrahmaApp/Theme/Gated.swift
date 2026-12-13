import SwiftUI
import AppKit
import UserNotifications
import BrahmaCore
import BrahmaAppModel

// Plan G (spec §6.3): the one drawing path for company text. A view draws only `Shown` (made by the company's `DisplayGate`
// or `Shown.engine`); this file holds the only non-literal `Text(verbatim:)`, the only pasteboard write and (Plan G9) the only
// notification text the display lint allows. A withheld value is drawn `text2` italic.

/// A `Shown` as a view.
struct GatedText: View {
    let shown: Shown

    init(_ shown: Shown) { self.shown = shown }

    var body: some View {
        if shown.isWithheld {
            Text(verbatim: shown.text).italic().foregroundStyle(BrahmaTheme.text2)
        } else {
            Text(verbatim: shown.text)
        }
    }
}

extension Text {
    /// A `Shown` as a `Text`, for `+` concatenation (`AnsiLinesView`, `RefStyle.marked`). Withheld: italic.
    init(shown: Shown) {
        self = shown.isWithheld ? Text(verbatim: shown.text).italic() : Text(verbatim: shown.text)
    }
}

/// Plan G12a: the `Shown` modifiers take a `shown:` label, so the display lint can tell a gated argument from a raw one
/// (`.help(shown: row.titleShown)` against `.help(row.title)`); the unlabelled forms take only a literal (SwiftUI's own).
extension View {
    func help(shown: Shown) -> some View { help(Text(verbatim: shown.text)) }
    func accessibilityLabel(shown: Shown) -> some View { accessibilityLabel(Text(verbatim: shown.text)) }
    func accessibilityValue(shown: Shown) -> some View { accessibilityValue(Text(verbatim: shown.text)) }
    func navigationTitle(shown: Shown) -> some View { navigationTitle(Text(verbatim: shown.text)) }
    /// An engine prefix and a gated text (`"Open " + label`): the prefix is an engine literal, the rest as the gate drew it.
    func accessibilityLabel(_ prefix: StaticString, shown: Shown) -> some View {
        accessibilityLabel(Text(verbatim: prefix.description) + Text(verbatim: shown.text))
    }
    /// A theme component's text (an engine literal or a `Shown`).
    func accessibilityLabel(shown theme: ThemeText) -> some View { accessibilityLabel(theme.text()) }
    func accessibilityLabel(_ prefix: StaticString, shown theme: ThemeText) -> some View {
        accessibilityLabel(Text(verbatim: prefix.description) + theme.text())
    }
}

extension Button where Label == Text {
    init(_ shown: Shown, action: @escaping () -> Void) {
        self.init(action: action) { Text(shown: shown) }
    }

    init(_ shown: Shown, role: ButtonRole?, action: @escaping () -> Void) {
        self.init(role: role, action: action) { Text(shown: shown) }
    }
}

extension Label where Title == Text, Icon == Image {
    init(_ shown: Shown, systemImage: String) {
        self.init { Text(shown: shown) } icon: { Image(systemName: systemImage) }
    }
}

/// The only way the app writes text to the pasteboard (spec §6.3, D8): a withheld `Shown` copies nothing and beeps.
enum Pasteboard {
    static func copy(_ shown: Shown) {
        guard !shown.isWithheld else {
            NSSound.beep()
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(shown.text, forType: .string)
    }
}

/// The only way the app sets a desktop notice's text (spec §6.8, D7): from a `GatedNotice`, gated at the moment of posting.
extension UNMutableNotificationContent {
    func setText(_ notice: GatedNotice) {
        title = notice.title.text
        body = notice.body.text
    }
}

/// What a theme component draws: an engine literal, a gated `Shown`, or (deprecated, until G11) a raw `String`.
enum ThemeText: Hashable {
    case engine(String)
    case shown(Shown)
    case raw(String)

    init(_ s: StaticString) { self = .engine(s.description) }

    /// The text drawn. `uppercased` applies to engine literals and raw strings (as before); a `Shown` is drawn exactly as
    /// gated, never re-cased (a case change after the gate is a change the gate did not see).
    func string(uppercased: Bool = false) -> String {
        switch self {
        case .engine(let s), .raw(let s): uppercased ? s.uppercased() : s
        case .shown(let s): s.text
        }
    }

    var isWithheld: Bool { if case .shown(let s) = self { s.isWithheld } else { false } }

    /// As a `Text` (`text2` italic when withheld is left to the caller's style; this marks it italic).
    func text(uppercased: Bool = false) -> Text {
        isWithheld ? Text(verbatim: string(uppercased: uppercased)).italic() : Text(verbatim: string(uppercased: uppercased))
    }
}

extension AppModel {
    /// Plan G12a: the selected company's observed gate, the one a view draws the company's text through.
    var companyGate: DisplayGate { displayGate(for: selectedCompanyId) }
}
