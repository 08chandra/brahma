import Foundation
import BrahmaSafety

public enum TerminalText {
    /// Makes agent-controlled text safe to print: every C0 control (including ESC, newline, tab), DEL and C1
    /// control becomes a space, so it cannot move the cursor, clear the screen or inject escape sequences.
    public static func sanitize(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { s in
            s.value < 0x20 || (0x7F...0x9F).contains(s.value) ? " " : s
        }))
    }

    /// Many lines of agent-controlled text, as the owner reads them to vouch for every character: each behind `  | `, so none
    /// passes for the command's own, and a character a terminal acts on or hides (a control, a bidi mark, a zero-width or tag
    /// character) written out as `<U+XXXX>`.
    public static func quoted(_ text: String) -> String {
        text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            "  | " + line.map { s in
                let hidden = s.value < 0x20 && s != "\t" || [.control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned]
                    .contains(s.properties.generalCategory) && s != "\t" || s.properties.isDefaultIgnorableCodePoint
                return hidden ? String(format: "<U+%04X>", s.value) : String(s)
            }.joined()
        }.joined(separator: "\n")
    }
}
