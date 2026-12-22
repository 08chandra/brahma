import Foundation

/// The clock behind a limit that must hold whatever else the engine is doing: a git that hangs, a turn that does not go.
///
/// Never `DispatchQueue.global()`: its threads and those of Swift's shared pool are one supply. While every thread of the pool
/// waits in a blocking call, it gets none, and the step that would end the wait never runs. A private serial queue gets a
/// thread from the system even then (`FullPoolTests`).
enum LimitTimer {
    /// All limits share it, so what runs here is short and never waits.
    private static let queue = DispatchQueue(label: "brahma.limits")

    /// Runs `body` in `seconds`, unless the timer returned is cancelled first; hold it until then. A cancelled one is gone at
    /// once, with all that `body` holds (a cancelled `DispatchWorkItem` stays until its time).
    static func start(_ seconds: TimeInterval, _ body: @escaping @Sendable () -> Void) -> any DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + seconds)
        timer.setEventHandler(handler: body)
        timer.resume()
        return timer
    }

    /// Runs `body` in `seconds`, whatever happens until then.
    static func after(_ seconds: TimeInterval, _ body: @escaping @Sendable () -> Void) {
        queue.asyncAfter(deadline: .now() + seconds, execute: body)
    }
}
