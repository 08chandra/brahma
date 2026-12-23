import Foundation

/// The settings an organization gives its members' claude program (`remote-settings.json` in the program's config folder, where it keeps
/// them between its runs). A turn on the owner's login runs under them as well as under Brahma's own. The sandbox check's turn uses no
/// login, so the program leaves them out there: a pass would say nothing of an agent's turn when they change what a turn may do.
///
/// So the check does not run under settings that hold anything but `harmless`, and their digest is part of the canary key: once they
/// change, a check has to pass again before a sandboxed agent starts.
struct ClaudeOrganizationSettings: Sendable, Equatable {
    /// What of them the canary key holds: the file's SHA-256, or `none`.
    var digest: String
    /// Why the check cannot vouch for a turn on the owner's login; nil when it can.
    var problem: String?

    static let fileName = "remote-settings.json"
    static let none = ClaudeOrganizationSettings(digest: "none", problem: nil)
    static let maxBytes = 1 << 20

    /// The settings that change nothing of what a turn may read, write, reach or run: texts, housekeeping, which login and which models.
    static let harmless: Set<String> = [
        "$schema", "attribution", "autoUpdatesChannel", "availableModels", "cleanupPeriodDays", "companyAnnouncements", "forceLoginMethod",
        "forceLoginOrgUUID", "includeCoAuthoredBy", "minimumVersion", "spinnerTipsEnabled",
    ]

    /// The file a turn's claude reads: in the config folder the turn's environment names, else in `~/.claude`.
    static func file(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        if let dir = environment["CLAUDE_CONFIG_DIR"], !dir.isEmpty { return URL(fileURLWithPath: dir).appending(path: fileName) }
        guard let home = environment["HOME"], !home.isEmpty else { return nil }
        return URL(fileURLWithPath: home).appending(path: ".claude/" + fileName)
    }

    /// As they are now. No file is none; one that cannot be read, or read as settings, is a problem. Blocking.
    static func current(environment: [String: String] = ProcessInfo.processInfo.environment) -> ClaudeOrganizationSettings {
        guard let file = file(environment: environment) else { return .none }
        var st = stat()
        guard stat(file.path, &st) == 0 else { return errno == ENOENT || errno == ENOTDIR ? .none : unreadable("unreadable") }
        do {
            let folder = try Place.resolved(file.deletingLastPathComponent(), kind: .directory)
            return of(Data(try SafeRead.smallText(fileName, under: folder, limit: maxBytes).utf8))
        } catch { return unreadable("unreadable") }
    }

    static func of(_ data: Data) -> ClaudeOrganizationSettings {
        let digest = SHA256.hex(data)
        let object: Any
        do { object = try JSONDepth.jsonObject(data) } catch { return unreadable(digest) }
        guard let settings = object as? [String: Any] else { return unreadable(digest) }
        let changing = settings.keys.filter { !harmless.contains($0) }.sorted()
        guard !changing.isEmpty else { return ClaudeOrganizationSettings(digest: digest, problem: nil) }
        let named = Store.flat(changing.prefix(8).joined(separator: ", "), max: 200) + (changing.count > 8 ? ", …" : "")
        return ClaudeOrganizationSettings(digest: digest, problem: "your organization's settings for claude can change what an agent may do (\(named)); "
                                          + "this check cannot run under them")
    }

    private static func unreadable(_ digest: String) -> ClaudeOrganizationSettings {
        ClaudeOrganizationSettings(digest: digest, problem: "your organization's settings for claude (\(fileName) in its config folder) could not be "
                                   + "read; this check cannot run without them")
    }
}
