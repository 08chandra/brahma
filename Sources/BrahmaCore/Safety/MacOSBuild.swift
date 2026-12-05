import Foundation

/// The macOS build this engine runs on (`25C56`), part of every sandbox canary key (Plan S Task S7c, addendum §5): a macOS
/// update that keeps the marketing version can still change the sandbox, so a new build needs a new pass. Read once per
/// process from `sysctlbyname("kern.osversion")` (what `sw_vers -buildVersion` prints), with no spawn. Off Darwin, or when
/// the read fails, it is `unknown` (a key no Mac's pass carries).
public enum MacOSBuild {
    public static let unknown = "unknown"

    public static func current() -> String { value }

    private static let value: String = read()

    static func read() -> String {
        #if canImport(Darwin)
        var size = 0
        guard sysctlbyname("kern.osversion", nil, &size, nil, 0) == 0, size > 1 else { return unknown }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.osversion", &buffer, &size, nil, 0) == 0 else { return unknown }
        let text = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? unknown : text
        #else
        return unknown
        #endif
    }
}
