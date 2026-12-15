import Foundation

/// Plan O Task O9 (spec §6.4.3): one self-contained HTML file. The CSP meta tag is the first element of `<head>`; inline CSS
/// only; no script, image, link, font or any URL the browser would load. Every company string is HTML-escaped (`&`, `<`,
/// `>`, `"`, `'`) after scrubbing and placed only in element text (never an attribute, a `<style>` block or a comment).
/// The colours follow Brahma's own dark theme tokens.
public enum ReplayHTML {
    public static let csp = "default-src 'none'; style-src 'unsafe-inline'"

    static let style = """
        body{margin:0;padding:24px;background:#16191f;color:#e6e8ec;font:14px/1.5 -apple-system,system-ui,sans-serif}
        h1{font-size:18px;margin:0 0 4px}h2{font-size:12px;letter-spacing:.08em;text-transform:uppercase;color:#9aa3b2;margin:24px 0 8px}
        table{border-collapse:collapse;width:100%}td{padding:4px 8px;border-bottom:1px solid #2a2f3a;vertical-align:top}
        td.t{color:#9aa3b2;white-space:nowrap;font:12px ui-monospace,monospace}td.s{color:#6fa8ff;white-space:nowrap}
        .m{color:#9aa3b2;font:12px ui-monospace,monospace}
        """

    public static func render(_ doc: ReplayDocument, tz: TimeZone = .current) -> Data {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = tz
        f.dateFormat = "yyyy-MM-dd HH:mm"
        var h = "<!DOCTYPE html>\n<html lang=\"en\">\n<head>\n"
        h += "<meta http-equiv=\"Content-Security-Policy\" content=\"\(csp)\">\n"
        h += "<meta charset=\"utf-8\">\n<title>\(escape(doc.title))</title>\n<style>\(style)</style>\n</head>\n<body>\n"
        h += "<h1>\(escape(doc.title))</h1>\n"
        h += "<p class=\"m\">\(escape(doc.manifest.statement))</p>\n"
        h += "<h2>Summary</h2>\n<p>\(escape(summary(doc)))</p>\n"
        h += "<h2>Timeline</h2>\n<table>\n"
        for line in doc.lines {
            let at = line.at.map { f.string(from: $0) } ?? ""
            h += "<tr><td class=\"t\">\(escape(at))</td><td class=\"s\">\(escape(line.section))</td><td>\(escape(line.text))</td></tr>\n"
        }
        h += "</table>\n<h2>Manifest</h2>\n<table>\n"
        let m = doc.manifest
        for (k, v) in [("subject", m.subject), ("generated", f.string(from: m.generatedAt)), ("brahma", m.brahmaVersion)] {
            h += "<tr><td class=\"t\">\(escape(k))</td><td>\(escape(v))</td></tr>\n"
        }
        for row in m.counts.rows {
            h += "<tr><td class=\"t\">\(escape(row.rule))</td><td>\(row.count)</td></tr>\n"
        }
        h += "</table>\n</body>\n</html>\n"
        return Data(h.utf8)
    }

    static func summary(_ doc: ReplayDocument) -> String {
        let sections = Set(doc.lines.map(\.section)).count
        return "\(doc.lines.count) lines in \(sections) section\(sections == 1 ? "" : "s")."
    }

    /// `&`, `<`, `>`, `"` and `'` as entities.
    public static func escape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for c in s {
            switch c {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.append(c)
            }
        }
        return out
    }

    /// What a reader sees: the tags removed (each a line break), the five entities decoded. For the second gate.
    public static func visibleText(_ html: String) -> String {
        let noStyle = html.replacingOccurrences(of: "<style>[\\s\\S]*?</style>", with: "\n", options: .regularExpression)
        let noTags = noStyle.replacingOccurrences(of: "<[^>]*>", with: "\n", options: .regularExpression)
        return noTags.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}
