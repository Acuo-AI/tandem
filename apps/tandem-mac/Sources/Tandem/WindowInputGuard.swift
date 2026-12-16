import AppKit
import ApplicationServices
import os

enum WindowInputError: LocalizedError {
    case permission, monitoring, moved, takeover, protectedField, unverified, declined

    var errorDescription: String? {
        switch self {
        case .permission: "Allow Accessibility for Tandem in System Settings to control this window."
        case .monitoring: "Check Input Monitoring for Tandem in System Settings to allow takeover."
        case .moved: "The window changed. Check it before trying again."
        case .takeover: "You have control."
        case .protectedField: "Enter this in the app yourself."
        case .unverified: "Check the window before trying that step again."
        case .declined: "Skipped that step."
        }
    }
}

final class WindowInputGuard: Sendable {
    private let stopped = OSAllocatedUnfairLock(initialState: false)
    let marker = Int64.random(in: 1...Int64.max)
    private let takeover: @Sendable () -> Void
    init(takeover: @escaping @Sendable () -> Void) { self.takeover = takeover }

    var active: Bool { !stopped.withLock { $0 } }

    func end() { stopped.withLock { $0 = true } }

    func input(tag: Int64) {
        guard tag != marker else { return }
        let notify = stopped.withLock { stopped in
            if stopped { return false }
            stopped = true
            return true
        }
        if notify { takeover() }
    }

    func check() throws {
        try Task.checkCancellation()
        guard active else { throw WindowInputError.takeover }
    }

    func watch() async throws {
        try check()
        let started = await withCheckedContinuation { ready in
            Thread.detachNewThread { [self] in
                let types: [CGEventType] = [.mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown,
                                            .leftMouseDragged, .rightMouseDragged, .otherMouseDragged, .scrollWheel,
                                            .keyDown, .flagsChanged]
                let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
                let callback: CGEventTapCallBack = { _, type, event, info in
                    if let info {
                        let guardState = Unmanaged<WindowInputGuard>.fromOpaque(info).takeUnretainedValue()
                        let disabled = type == .tapDisabledByTimeout || type == .tapDisabledByUserInput
                        guardState.input(tag: disabled ? 0 : event.getIntegerValueField(.eventSourceUserData))
                    }
                    return Unmanaged.passUnretained(event)
                }
                guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                                   eventsOfInterest: mask, callback: callback, userInfo: Unmanaged.passUnretained(self).toOpaque()),
                      let source = CFMachPortCreateRunLoopSource(nil, port, 0) else {
                    ready.resume(returning: false)
                    return
                }
                CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .defaultMode)
                CGEvent.tapEnable(tap: port, enable: true)
                ready.resume(returning: true)
                while active && CGEvent.tapIsEnabled(tap: port) {
                    CFRunLoopRunInMode(.defaultMode, 0.05, true)
                }
                input(tag: 0)
                CFMachPortInvalidate(port)
                CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .defaultMode)
            }
        }
        guard started else { throw AXIsProcessTrusted() ? WindowInputError.monitoring : WindowInputError.permission }
        try check()
    }

    func chord(_ down: () throws -> Void, release: () -> Void) throws {
        try check()
        try down()
        defer { release() }
        try check()
    }
}

struct WindowInputTarget: Sendable, Equatable {
    let pid: pid_t
    let window: CGWindowID
    let bounds: CGRect
    let observation: UUID
    let session: UUID

    func validate(_ latest: Self?, permission: Bool, front: pid_t?) throws {
        guard permission else { throw WindowInputError.permission }
        guard self == latest, pid == front else { throw WindowInputError.moved }
    }
}
