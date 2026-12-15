import Foundation
import GRDB

/// What an error says when it is printed. GRDB's `RowDecodingError` describes itself with the whole row it could not read, and a
/// `DecodingError` can quote the value it refused: both hold company text, so a fixed text with the error's type stands for
/// them. Every error the CLI prints goes through here.
public enum ErrorText {
    static let row = "a database row could not be decoded (RowDecodingError)"
    static let data = "data could not be decoded (DecodingError)"

    /// `error` as it may be printed: never a row.
    public static func shown(_ error: any Error) -> String { fixed(error) ?? withoutRow("\(error)") }

    /// The engine's own text for an error that quotes stored data, nil for any other.
    public static func fixed(_ error: any Error) -> String? {
        switch error {
        case is RowDecodingError: row
        case is DecodingError: data
        default: nil
        }
    }

    /// What can be said of an error without any text it carries: a database error's SQLite code.
    public static func code(_ error: any Error) -> String? {
        fixed(error) ?? (error as? DatabaseError).map { "SQLite error \($0.resultCode.rawValue)" }
    }

    /// `text` with a row decoding error someone put in a text of their own replaced, to its end (GRDB's text ends with the row
    /// and the statement's arguments).
    public static func withoutRow(_ text: String) -> String {
        guard let found = text.range(of: #"(could not decode |column not found: |prefetch key not found: |scope not found: |key not found: )[\s\S]*\brow: \["#,
                                     options: .regularExpression) else { return text }
        return text[..<found.lowerBound] + row
    }
}
