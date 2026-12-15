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

extension Text {
    /// Plan G12a: rendered Markdown as its gate passed it (`DisplayGate.markdown`).
    init(shown: ShownMarkdown) { self.init(shown.attributed) }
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

/// Plan G12b: the `Shown` titles take a `shown:` label too, so the display lint tells a gated title from a raw one
/// (`Button(shown: row.shownApproveLabel)` against `Button(row.title)`); the unlabelled forms take only a literal (SwiftUI's
/// own). Each takes a `Shown` and nothing else: no `String`, `StringProtocol` or `LocalizedStringKey` overload has this label.
extension Button where Label == Text {
    init(shown: Shown, action: @escaping () -> Void) {
        self.init(action: action) { Text(shown: shown) }
    }

    init(shown: Shown, role: ButtonRole?, action: @escaping () -> Void) {
        self.init(role: role, action: action) { Text(shown: shown) }
    }
}

extension Label where Title == Text, Icon == Image {
    init(shown: Shown, systemImage: String) {
        self.init { Text(shown: shown) } icon: { Image(systemName: systemImage) }
    }
}

/// Plan G final fix wave (MUST 1): a text field's title (its accessibility label) as a `Shown`, so an agent-written field label
/// (`HumanTaskField.label`) is gated like a `Button(shown:)` title. Each takes a `Shown` and nothing else.
extension TextField where Label == Text {
    init(shown: Shown, text: Binding<String>, prompt: Text? = nil) {
        self.init(text: text, prompt: prompt) { Text(shown: shown) }
    }
}

extension SecureField where Label == Text {
    init(shown: Shown, text: Binding<String>, prompt: Text? = nil) {
        self.init(text: text, prompt: prompt) { Text(shown: shown) }
    }
}

/// The only way the app writes text to the pasteboard (spec §6.3, D8): a withheld `Shown` copies nothing and beeps.
/// Controller ruling (final review half B): the text is checked again with every company's values read now
/// (`AppModel.pasteboardCheck`); a value of any company, or a secret that can't be read, copies nothing, beeps and says why.
enum Pasteboard {
    @MainActor static func copy(_ shown: Shown, model: AppModel) async {
        switch await model.pasteboardCheck(shown) {
        case .refused(let why):
            NSSound.beep()
            model.reportEngine(why)
        case .copy(let text):
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }
}

/// The only way the app sets a desktop notice's text (spec §6.8, D7): from a `GatedNotice`, gated at the moment of posting.
extension UNMutableNotificationContent {
    func setText(_ notice: GatedNotice) {
        title = notice.title.text
        body = notice.body.text
    }
}

/// What a theme component draws: engine words or a gated `Shown`. G10–G12a fix round 1 (MUST 3): there is no `String`
/// case; engine words are made only from a literal or an `EngineText` (`EngineWords`), so no raw `String` satisfies a
/// component's `shown:`.
enum ThemeText: Hashable {
    case engine(EngineWords)
    case shown(Shown)

    init(_ s: StaticString) { self = .engine(EngineWords(s)) }
    /// Engine wording with numbers and engine tokens (`EngineText`).
    init(engine e: EngineText) { self = .engine(EngineWords(e)) }

    /// The text drawn. `uppercased` applies to engine words (as before); a `Shown` is drawn exactly as gated, never re-cased
    /// (a case change after the gate is a change the gate did not see).
    func string(uppercased: Bool = false) -> String {
        switch self {
        case .engine(let w): uppercased ? w.text.uppercased() : w.text
        case .shown(let s): s.text
        }
    }

    var isWithheld: Bool { if case .shown(let s) = self { s.isWithheld } else { false } }

    /// As a `Text` (`text2` italic when withheld is left to the caller's style; this marks it italic).
    func text(uppercased: Bool = false) -> Text {
        isWithheld ? Text(verbatim: string(uppercased: uppercased)).italic() : Text(verbatim: string(uppercased: uppercased))
    }
}

/// Engine words a theme component may draw (and upper-case): made only from a literal or an `EngineText`.
struct EngineWords: Hashable {
    let text: String
    init(_ s: StaticString) { text = s.description }
    init(_ e: EngineText) { text = e.string }
}

/// Plan G12a: the selected company's observed gate, for a leaf view that draws company text without the app model (a chip, a
/// row). Set at the window's root from `AppModel.companyGate` (observed there, so a value stored later redraws every
/// reader); `.unread` (every company text withheld) where no root set it.
private struct DisplayGateKey: EnvironmentKey { static let defaultValue: DisplayGate = .unread }

extension EnvironmentValues {
    var displayGate: DisplayGate {
        get { self[DisplayGateKey.self] }
        set { self[DisplayGateKey.self] = newValue }
    }
}


