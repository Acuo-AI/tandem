import AppKit
import ApplicationServices
import CryptoKit
import os

@MainActor
final class WindowControlSession {
    let id = UUID()
    let share: UUID
    private(set) var owner: UUID?
    private(set) var input: WindowInputGuard?
    private let enabled = OSAllocatedUnfairLock(initialState: true)
    var active: Bool { enabled.withLock { $0 } }
    let device: WindowControlDevice

    init(_ share: UUID, device: WindowControlDevice = .mac) {
        self.share = share
        self.device = device
    }

    func begin(_ turn: NativeConversationTurn) throws {
        guard active, owner == nil, turn.sharedWindow?.control == id, turn.sharedWindowID == share else {
            throw WindowInputError.takeover
        }
        owner = turn.assistantMessageID
    }

    func arm(_ stopped: @escaping @MainActor @Sendable () -> Void) async throws -> WindowInputGuard {
        guard active, owner != nil else { throw WindowInputError.takeover }
        input?.end()
        let probe = WindowInputGuard { [enabled] in
            enabled.withLock { $0 = false }
            Task { @MainActor in stopped() }
        }
        input = probe
        try await device.listen(probe)
        try probe.check()
        return probe
    }

    func disarm() {
        input?.end()
        input = nil
    }

    func finish(_ turn: NativeConversationTurn) {
        guard owner == turn.assistantMessageID else { return }
        disarm()
        owner = nil
    }

    func stop() {
        enabled.withLock { $0 = false }
        disarm()
    }
}

@MainActor
struct WindowPreparedStep {
    let label: String
    let fingerprint: String
    var typedResult: String?
    var windowTitle: String?
    var editField = false
    let execute: @MainActor (WindowInputGuard) throws -> Void
    let verify: @MainActor (WindowInputGuard) async throws -> Bool
}

@MainActor
struct WindowControlDevice {
    var listen: @MainActor (WindowInputGuard) async throws -> Void
    var activate: @MainActor (SharedWindow, WindowInputGuard) async throws -> Void
    var prepare: @MainActor (SharedWindow, WindowStep, WindowInputGuard) throws -> WindowPreparedStep

    static let mac = Self(listen: { try await $0.watch() }, activate: { session, control in
        try control.check()
        guard AXIsProcessTrusted() else { throw WindowInputError.permission }
        guard session.active, let app = NSRunningApplication(processIdentifier: session.inputPID),
              WindowInput.bounds(session.inputPID, session.inputWindow) != nil else { throw WindowInputError.moved }
        if !app.isActive {
            guard NSApp.isActive else { throw WindowInputError.takeover }
            try control.check()
            guard app.activate() else { throw WindowInputError.moved }
            try await Task.sleep(for: .milliseconds(250))
        }
        try control.check()
        guard session.active, app.isActive else { throw WindowInputError.moved }
    }, prepare: { session, step, control in
        guard let target = session.inputTarget else { throw WindowInputError.moved }
        let input = WindowInput(target: target, step: step, guardState: control)
        let before = try input.focus(session.inputTarget)
        let name = before.label.trimmingCharacters(in: .whitespacesAndNewlines)
        let identifier = before.element.attribute(kAXIdentifierAttribute) as? String ?? ""
        let relative = before.frame.offsetBy(dx: -target.bounds.minX, dy: -target.bounds.minY)
        let identity = nativeTaskDigest(try nativeTaskEncoded([identifier, name, NSStringFromRect(relative)]))
        let edited = before.window.edited
        let wasFocused = before.element.attribute(kAXFocusedAttribute) as? Bool
        let state = before.element.controlState
        let frame = session.current
        let scrollBar = step.viewportDirection.flatMap { before.element.scrollBar(horizontal: ["left", "right"].contains($0)) }
        let position = scrollBar?.attribute(kAXValueAttribute) as? Double
        var stateKey = [identity, before.title, before.oldValue ?? "", before.selection.map(NSStringFromRange) ?? ""]
        if let position { stateKey.append(String(position)) }
        if step.kind == .click || step.kind == .key { stateKey += state.keys.sorted().map { $0 + String(state[$0] == true) } }
        if step.kind == .scroll && position == nil || step.kind == .key && before.selection == nil, let frame {
            stateKey.append(nativeTaskDigest(frame.bytes))
        }
        let fingerprint = nativeTaskDigest(try nativeTaskEncoded(stateKey))
        let selected = before.selection
        let expected: String?
        let typedResult: String?
        if step.kind == .type, let old = before.oldValue, let selection = selected,
           let range = Range(selection, in: old), let text = step.value {
            let replacement = old.replacingCharacters(in: range, with: text)
            let cursor = NSRange(location: selection.location + text.utf16.count, length: 0)
            expected = replacement
            typedResult = nativeTaskDigest(try nativeTaskEncoded([identity, before.title, replacement, NSStringFromRange(cursor)]))
        } else {
            expected = nil
            typedResult = nil
        }
        let role = before.element.attribute(kAXRoleAttribute) as? String
        let field = role == kAXTextFieldRole || role == kAXTextAreaRole
        return WindowPreparedStep(label: name, fingerprint: fingerprint, typedResult: typedResult,
                                  windowTitle: before.title.isEmpty ? nil : before.title, editField: field, execute: { probe in
            let sender = WindowInput(target: target, step: step, guardState: probe)
            try sender.perform(before, current: { session.inputTarget })
        }, verify: { probe in
            for _ in 0..<10 {
                try await Task.sleep(for: .milliseconds(80))
                try probe.check()
                guard session.active, AXIsProcessTrusted(),
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid,
                      WindowInput.bounds(target.pid, target.window) == target.bounds,
                      let current = WindowInput.Element(ref: AXUIElementCreateApplication(target.pid)).element(kAXFocusedWindowAttribute),
                      CFEqual(before.window.ref, current.ref) else { throw WindowInputError.moved }
                if let direction = step.viewportDirection {
                    if let position, let value = scrollBar?.attribute(kAXValueAttribute) as? Double {
                        if step.moved(from: position, to: value) { return true }
                    } else if let frame, let current = session.current, let target = step.target,
                              current.scrolled(target, from: frame, direction: direction) { return true }
                }
                if step.kind == .scroll { continue }
                if step.kind == .type {
                    if let value = before.element.text, value != before.oldValue {
                        if let expected, value == expected { return true }
                        if expected == nil, value == step.value { return true }
                    }
                } else if step.kind == .key && step.value == "save" {
                    if edited == true, current.edited == false { return true }
                } else if step.kind == .key && step.value == "selectAll" {
                    if let count = before.oldValue?.utf16.count, count > 0,
                       before.element.selection == NSRange(location: 0, length: count) { return true }
                } else if let focused = WindowInput.Element(ref: AXUIElementCreateApplication(target.pid)).element(kAXFocusedUIElementAttribute) {
                    if step.kind == .click, wasFocused != true, CFEqual(focused.ref, before.element.ref),
                       before.element.attribute(kAXFocusedAttribute) as? Bool == true { return true }
                    if step.kind == .key && !CFEqual(focused.ref, before.element.ref) { return true }
                    if before.element.text != before.oldValue || before.element.selection != selected { return true }
                    if step.changedControl(state, before.element.controlState) { return true }
                }
            }
            return false
        })
    })
}

extension WindowStep {
    var viewportDirection: String? {
        guard kind == .key || kind == .scroll else { return nil }
        switch value {
        case "pageDown", "end": return "down"
        case "pageUp", "home": return "up"
        case "up", "down", "left", "right": return value
        default: return nil
        }
    }

    func moved(from initial: Double, to current: Double) -> Bool {
        guard let direction = viewportDirection else { return false }
        return direction == "up" || direction == "left" ? current < initial : current > initial
    }

    func changedControl(_ initial: [String: Bool], _ current: [String: Bool]) -> Bool {
        guard kind == .click || kind == .key else { return false }
        return initial.contains { key, value in current[key].map { $0 != value } == true }
    }
}

extension WindowInput.Element {
    var controlState: [String: Bool] {
        var state = [String: Bool]()
        for key in [kAXSelectedAttribute, kAXExpandedAttribute, kAXValueAttribute] {
            if let value = attribute(key) as? Bool { state[key] = value }
        }
        return state
    }

    var edited: Bool? {
        (attribute(kAXEditedAttribute) as? Bool) ?? (element(kAXCloseButtonAttribute)?.attribute(kAXEditedAttribute) as? Bool)
    }

    func scrollBar(horizontal: Bool) -> Self? {
        var current: Self? = self
        var seen = Set<CFHashCode>()
        while let element = current, seen.insert(CFHash(element.ref)).inserted {
            if let bar = element.element(horizontal ? kAXHorizontalScrollBarAttribute : kAXVerticalScrollBarAttribute) { return bar }
            current = element.element(kAXParentAttribute)
        }
        return nil
    }

    var selection: NSRange? {
        guard let value = attribute(kAXSelectedTextRangeAttribute), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var range = CFRange()
        guard AXValueGetValue(value as! AXValue, .cfRange, &range), range.location >= 0, range.length >= 0 else { return nil }
        return NSRange(location: range.location, length: range.length)
    }
}

extension SharedWindow {
    func captureAfterInput(previous: UUID, probe: WindowInputGuard) async throws {
        let deadline = ContinuousClock.now + .seconds(1)
        while active, current?.id == previous, ContinuousClock.now < deadline {
            try probe.check()
            try await Task.sleep(for: .milliseconds(50))
        }
        try probe.check()
        guard active, current != nil else { throw WindowInputError.moved }
    }

    func matching(_ original: SharedWindowPixels, probe: WindowInputGuard,
                  validate: @MainActor @Sendable () async throws -> Void) async throws -> SharedWindowPixels {
        let deadline = ContinuousClock.now + .seconds(1)
        while true {
            try await validate()
            try probe.check()
            guard active, let current, current.width == original.width, current.height == original.height,
                  current.stride == original.stride else { throw WindowGuidance.changed }
            if current.id == original.id || current.bytes == original.bytes { return current }
            guard ContinuousClock.now < deadline else { throw WindowGuidance.changed }
            try await Task.sleep(for: .milliseconds(80))
        }
    }

    var inputTarget: WindowInputTarget? {
        guard active, let current, let bounds = WindowInput.bounds(inputPID, inputWindow) else { return nil }
        return WindowInputTarget(pid: inputPID, window: inputWindow, bounds: bounds, observation: current.id, session: id)
    }
}
