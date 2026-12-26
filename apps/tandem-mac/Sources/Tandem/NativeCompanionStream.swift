import Foundation
import os

enum NativeCompanionStream {
    @TaskLocal static var receive: NativeHostRun.Progress?
    private static let active = OSAllocatedUnfairLock<[String: NativeHostRun.Progress]>(initialState: [:])

    static func attach(_ job: NativeTaskGenerationJob) {
        guard let receive else { return }
        active.withLock { $0[job.id] = receive }
    }

    static func detach(_ job: NativeTaskGenerationJob) {
        active.withLock { $0[job.id] = nil }
    }

    static func receiver(_ job: NativeTaskGenerationJob) -> NativeHostRun.Progress? {
        active.withLock { $0[job.id] }
    }
}
