import Foundation

/// Whether the engine's LaunchAgent is installed and loaded (Plan R Task 14; `ServiceInstaller` fills it in, Task 17).
public enum InstallerStatus: String, Codable, Equatable, Sendable, CaseIterable {
    case notInstalled, installed, loaded, disabledByUser, unmanaged
}
