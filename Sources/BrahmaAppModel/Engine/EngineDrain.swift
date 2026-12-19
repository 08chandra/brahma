import Foundation
import BrahmaCore
import BrahmaEngineClient
import BrahmaService

/// `EngineDrain` (BrahmaService) as the boot window draws it.
extension EngineDrain {
    /// The live service as the boot window shows it: engine numbers and its build, no stored value.
    public struct Info: Equatable, Sendable {
        public var pid: Int32
        public var build: BuildStamp
        public var state: ServiceState
        public var running: RunningWork

        /// The line the boot window draws (engine words, the build stamp and numbers: the no-values gate, line-capped).
        public var shown: Shown {
            DisplayGate.noStoredValues().line("The engine (pid \(pid), Brahma \(build.version), build \(build.build)) is \(state.word)"
                                              + (running == .unknown ? "; it did not say what it runs."
                                                  : " with \(RunningWork.phrase(count)) running."), max: 400)
        }

        private var count: Int { if case .count(let n) = running { n } else { 0 } }

        /// What stopping it now does, as drawn (the count may have changed since it was read).
        public var stopHint: Shown {
            switch running {
            case .count(0): .engine("Stopping it now lets this version's engine start; work it starts by then is interrupted.")
            case .count(1): .engine("Stopping it now interrupts its 1 turn or other work; this version's engine then starts.")
            case .count(let n): .engine("Stopping it now interrupts its \(n) turns or other work; this version's engine then starts.")
            case .unknown: .engine("Stopping it now interrupts any turns or other work it runs; this version's engine then starts.")
            }
        }
    }

    /// The live service's state and running work, or nil when none answers.
    public var info: Info? {
        status().map { Info(pid: $0.pid, build: $0.build, state: $0.state, running: RunningWork($0.drainable)) }
    }
}

extension ServiceState {
    /// The state in a few engine words, for the boot window's line.
    var word: String {
        switch self {
        case .starting: "starting"
        case .doctoring: "checking its tools"
        case .recovering: "recovering"
        case .running: "running"
        case .suspended: "paused for an owner command"
        case .draining: "finishing its running work before it restarts"
        case .stopping: "stopping"
        case .stopped: "stopped"
        case .waitingForLock: "waiting for another engine to stop"
        case .failed: "failed"
        case .crashLoop: "stopped after repeated crashes"
        }
    }
}
