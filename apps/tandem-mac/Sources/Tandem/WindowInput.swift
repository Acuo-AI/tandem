import AppKit
import ApplicationServices

@MainActor
struct WindowInput {
    let target: WindowInputTarget
    let step: WindowStep
    let guardState: WindowInputGuard

    struct Element {
        let ref: AXUIElement

        func attribute(_ key: String) -> CFTypeRef? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(ref, key as CFString, &value) == .success else { return nil }
            return value
        }

        func element(_ key: String) -> Self? {
            guard let value = attribute(key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return Self(ref: value as! AXUIElement)
        }

        func hit(at point: CGPoint) -> Self? {
            var value: AXUIElement?
            guard AXUIElementCopyElementAtPosition(ref, Float(point.x), Float(point.y), &value) == .success,
                  let value else { return nil }
            return Self(ref: value)
        }

        var frame: CGRect? {
            guard let location = attribute(kAXPositionAttribute), let size = attribute(kAXSizeAttribute),
                  CFGetTypeID(location) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
            var origin = CGPoint.zero
            var extent = CGSize.zero
            guard AXValueGetValue(location as! AXValue, .cgPoint, &origin),
                  AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
            return CGRect(origin: origin, size: extent)
        }

        var text: String? { attribute(kAXValueAttribute) as? String }
        var label: String {
            for key in [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXRoleDescriptionAttribute] {
                if let value = attribute(key) as? String, !value.isEmpty { return value }
            }
            return ""
        }
        var secure: Bool { attribute(kAXSubroleAttribute) as? String == kAXSecureTextFieldSubrole }
        func supports(_ action: String) -> Bool {
            var list: CFArray?
            return AXUIElementCopyActionNames(ref, &list) == .success && (list as? [String])?.contains(action) == true
        }
        func canSet(_ key: String) -> Bool {
            var writable = DarwinBoolean(false)
            return AXUIElementIsAttributeSettable(ref, key as CFString, &writable) == .success && writable.boolValue
        }
    }

    struct Focus {
        let window: Element
        let element: Element
        let frame: CGRect
        let point: CGPoint
        let label: String
        let title: String
        let oldValue: String?
        let selection: NSRange?

        func same(as other: Focus) -> Bool {
            CFEqual(window.ref, other.window.ref) && CFEqual(element.ref, other.element.ref) &&
                frame == other.frame && label == other.label && title == other.title && oldValue == other.oldValue && selection == other.selection
        }
    }

    static let notificationCenterPath = FileManager.default.urls(for: .libraryDirectory, in: .systemDomainMask).first?
        .appendingPathComponent("CoreServices/NotificationCenter.app", isDirectory: true).path

    static func notificationBackdrop(_ path: String?, frame: CGRect, display: CGRect, hit: Element, systemHit: () -> Element?) -> Bool {
        guard let path, path == notificationCenterPath, frame == display,
              let actual = systemHit() else { return false }
        return CFEqual(hit.ref, actual.ref)
    }

    static func bounds(_ pid: pid_t, _ window: CGWindowID, at target: (point: CGPoint, hit: Element)? = nil) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else { return nil }
        for item in list {
            guard let dictionary = item[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: dictionary as CFDictionary), !frame.isEmpty else { continue }
            if item[kCGWindowNumber as String] as? CGWindowID == window {
                return item[kCGWindowOwnerPID as String] as? pid_t == pid ? frame : nil
            }
            guard let target, frame.contains(target.point), (item[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { continue }
            var display = CGDirectDisplayID()
            var count: UInt32 = 0
            guard let owner = item[kCGWindowOwnerPID as String] as? pid_t,
                  CGGetDisplaysWithPoint(target.point, 1, &display, &count) == .success, count == 1 else { return nil }
            let path = NSRunningApplication(processIdentifier: owner)?.bundleURL?.path
            let backdrop = notificationBackdrop(path, frame: frame, display: CGDisplayBounds(display), hit: target.hit) {
                Element(ref: AXUIElementCreateSystemWide()).hit(at: target.point)
            }
            guard backdrop else { return nil }
        }
        return nil
    }

    func validate(_ current: WindowInputTarget?) throws {
        try guardState.check()
        try target.validate(current, permission: AXIsProcessTrusted(), front: NSWorkspace.shared.frontmostApplication?.processIdentifier)
    }

    func focus(_ current: WindowInputTarget?) throws -> Focus {
        try validate(current)
        guard let rect = step.target?.rect(in: target.bounds) else { throw WindowStep.invalid }
        let point = CGPoint(x: rect.midX, y: rect.midY)
        let app = Element(ref: AXUIElementCreateApplication(target.pid))
        guard let window = app.element(kAXFocusedWindowAttribute), window.frame == target.bounds,
              let hit = app.hit(at: point), Self.bounds(target.pid, target.window, at: (point, hit)) == target.bounds else {
            throw WindowInputError.moved
        }
        let element: Element
        if step.kind == .key || step.kind == .type {
            guard let focused = app.element(kAXFocusedUIElementAttribute), CFEqual(focused.ref, hit.ref) else {
                throw WindowInputError.moved
            }
            element = focused
        } else {
            element = hit
        }
        guard let owner = element.element(kAXWindowAttribute), CFEqual(owner.ref, window.ref),
              let frame = element.frame, frame.contains(point), !frame.isEmpty else { throw WindowInputError.moved }
        guard !element.secure else { throw WindowInputError.protectedField }
        return Focus(window: window, element: element, frame: frame, point: point, label: element.label,
                     title: window.attribute(kAXTitleAttribute) as? String ?? "", oldValue: element.text, selection: element.selection)
    }

    func post(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: guardState.marker)
        if event.type == .leftMouseDown || event.type == .leftMouseUp || event.type == .scrollWheel {
            event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(target.window))
            event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(target.window))
        }
        event.postToPid(target.pid)
    }

    static let codes: [String: (CGKeyCode, CGEventFlags)] = [
        "tab": (48, []), "backtab": (48, .maskShift), "return": (36, []), "escape": (53, []),
        "up": (126, []), "down": (125, []), "left": (123, []), "right": (124, []),
        "home": (115, []), "end": (119, []), "pageUp": (116, []), "pageDown": (121, []),
        "selectAll": (0, .maskCommand), "save": (1, .maskCommand), "space": (49, []), "delete": (51, [])
    ]

    func pair(_ down: CGEvent?, _ up: CGEvent?, current: () -> WindowInputTarget?) throws {
        guard let down, let up else { throw WindowInputError.unverified }
        try guardState.chord({
            try validate(current())
            try guardState.check()
            post(down)
        }, release: { post(up) })
    }

    func perform(_ before: Focus, current: () -> WindowInputTarget?) throws {
        let live = try focus(current())
        guard before.same(as: live) else { throw WindowInputError.moved }
        let field = live.element
        switch step.kind {
        case .click where field.supports(kAXPressAction):
            try validate(current())
            guard AXUIElementPerformAction(field.ref, kAXPressAction as CFString) == .success else { throw WindowInputError.unverified }
        case .click where field.attribute(kAXRoleAttribute) as? String == kAXTextFieldRole &&
                          field.attribute(kAXFocusedAttribute) as? Bool != true && field.canSet(kAXFocusedAttribute):
            try validate(current())
            guard AXUIElementSetAttributeValue(field.ref, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success else {
                throw WindowInputError.unverified
            }
        case .click:
            func mouse(_ type: NSEvent.EventType) -> CGEvent? {
                let point = CGPoint(x: live.point.x - target.bounds.minX, y: target.bounds.maxY - live.point.y)
                let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: Int(target.window),
                                               context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)?.cgEvent
                event?.location = live.point
                return event
            }
            try pair(mouse(.leftMouseDown), mouse(.leftMouseUp), current: current)
        case .type:
            guard let text = step.value else { throw WindowStep.invalid }
            if field.canSet(kAXSelectedTextAttribute) {
                try validate(current())
                guard AXUIElementSetAttributeValue(field.ref, kAXSelectedTextAttribute as CFString, text as CFString) == .success else {
                    throw WindowInputError.unverified
                }
                return
            }
            for character in text {
                let check = try focus(current())
                guard CFEqual(field.ref, check.element.ref) else { throw WindowInputError.moved }
                let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)
                let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false)
                let units = Array(character.utf16)
                down?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                up?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                try pair(down, up, current: current)
            }
        case .key:
            guard let (key, flags) = Self.codes[step.value ?? ""] else { throw WindowStep.invalid }
            let down = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true)
            let up = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false)
            down?.flags = flags
            up?.flags = flags
            try pair(down, up, current: current)
        case .scroll:
            let vertical: Int32 = step.value == "up" ? 5 : step.value == "down" ? -5 : 0
            let horizontal: Int32 = step.value == "left" ? 5 : step.value == "right" ? -5 : 0
            let action = vertical < 0 || horizontal < 0 ? kAXIncrementAction : kAXDecrementAction
            if let bar = field.scrollBar(horizontal: horizontal != 0) {
                if bar.supports(action) {
                    try validate(current())
                    guard AXUIElementPerformAction(bar.ref, action as CFString) == .success else { throw WindowInputError.unverified }
                    return
                }
                if bar.canSet(kAXValueAttribute), let position = bar.attribute(kAXValueAttribute) as? Double,
                   bar.attribute(kAXRoleAttribute) as? String == kAXScrollBarRole {
                    let low = bar.attribute(kAXMinValueAttribute) as? Double ?? 0
                    let high = bar.attribute(kAXMaxValueAttribute) as? Double ?? 1
                    guard low < high, (low...high).contains(position) else { throw WindowInputError.moved }
                    let delta = (high - low) / 5
                    let next = action == kAXIncrementAction ? min(high, position + delta) : max(low, position - delta)
                    try validate(current())
                    guard next != position, AXUIElementSetAttributeValue(bar.ref, kAXValueAttribute as CFString, next as NSNumber) == .success else {
                        throw WindowInputError.unverified
                    }
                    return
                }
            }
            guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2,
                                      wheel1: vertical, wheel2: horizontal, wheel3: 0) else { throw WindowInputError.unverified }
            event.location = live.point
            try validate(current())
            post(event)
        default: throw WindowStep.invalid
        }
    }
}
