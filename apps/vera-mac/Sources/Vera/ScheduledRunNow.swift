import Foundation

enum ScheduledRunNow {
    static let alreadyRunning = "This schedule is already running."
    static let couldNotStart = "This schedule couldn't start. Try again in a moment."

    static func line(started: NativeScheduleRun?, alreadyRunning running: Bool) -> String? {
        if running { return alreadyRunning }
        guard let started, ![NativeScheduleOutcome.couldNotStart, .skipped].contains(started.outcome) else { return couldNotStart }
        return nil
    }

    static func hasRunningRun(_ runs: [NativeScheduleRun]?) -> Bool {
        runs?.contains { $0.outcome == .running } ?? false
    }
}
