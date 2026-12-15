import Foundation
import BrahmaSafety
import BrahmaFoundation

/// The running engine's model gateway as the engine recorded it at its start (Plan X1 Task 17, `ownerSettings.gatewayPort` and
/// `gatewayProblem`), for the doctor's `gateway` item in another process. No record: no engine is running.
public enum GatewayStatus: Equatable, Sendable {
    /// Serving on `127.0.0.1:<port>`.
    case listening(port: Int)
    /// The engine runs without its gateway: API and routed turns wait; subscription turns are unaffected.
    case notRunning(String)
}
