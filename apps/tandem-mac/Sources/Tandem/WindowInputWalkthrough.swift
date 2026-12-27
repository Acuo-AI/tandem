import AppKit
import ApplicationServices

@MainActor
final class WindowInputWalkthrough: NSObject, NSTextFieldDelegate {
    nonisolated static let move = Data("move".utf8)
    static let offset: CGFloat = 32
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 390), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    let heading = NSTextField(frame: NSRect(x: 32, y: 318, width: 450, height: 32))
    let amount = NSTextField(frame: NSRect(x: 230, y: 8, width: 120, height: 28))

    final class Grid: NSView {
        override var isFlipped: Bool { true }
    }

    func controlTextDidChange(_ notification: Notification) {
        window.isDocumentEdited = true
    }

    @objc func save(_ sender: Any?) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".csv")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let row = heading.stringValue + "," + amount.stringValue
            try Data(row.utf8).write(to: url, options: .withoutOverwriting)
            let saved = try String(contentsOf: url, encoding: .utf8)
            FileHandle.standardOutput.write(Data(("Saved " + saved + "\n").utf8))
            window.isDocumentEdited = false
        } catch {
            window.isDocumentEdited = true
        }
    }

    func show() {
        let menu = NSMenu()
        let app = NSMenuItem()
        app.submenu = NSMenu()
        menu.addItem(app)
        let file = NSMenu(title: "File")
        file.addItem(withTitle: "Save", action: #selector(save), keyEquivalent: "s").target = self
        let item = NSMenuItem()
        item.submenu = file
        menu.addItem(item)
        NSApp.mainMenu = menu
        let scroll = NSScrollView(frame: NSRect(x: 32, y: 24, width: 450, height: 270))
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .legacy
        let cells = Grid(frame: NSRect(x: 0, y: 0, width: 410, height: 1200))
        for index in 0..<30 {
            let label = NSTextField(labelWithString: "Row \(index + 1)")
            label.frame = NSRect(x: 8, y: 12 + 40 * index, width: 185, height: 24)
            cells.addSubview(label)
            let field = index == 0 ? amount : NSTextField(frame: NSRect(x: 230, y: 8 + 40 * index, width: 120, height: 28))
            field.delegate = self
            cells.addSubview(field)
        }
        scroll.documentView = cells
        window.contentView?.addSubview(scroll)
        window.contentView?.addSubview(heading)
        let find = NSSearchField(frame: NSRect(x: 320, y: 319, width: 150, height: 30))
        window.contentView?.addSubview(find)
        heading.delegate = self
        heading.setAccessibilityLabel("Item")
        amount.setAccessibilityLabel("Quantity")
        window.autorecalculatesKeyViewLoop = false
        window.initialFirstResponder = heading
        heading.nextKeyView = amount
        amount.nextKeyView = find
        find.nextKeyView = heading
        window.title = "Disposable order"
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(find)
        NSApp.activate(ignoringOtherApps: true)
    }

    static func editor() -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let fixture = WindowInputWalkthrough()
        FileHandle.standardInput.readabilityHandler = { handle in
            handle.readabilityHandler = nil
            guard handle.availableData == move else { return }
            DispatchQueue.main.async {
                fixture.window.setFrameOrigin(fixture.window.frame.offsetBy(dx: offset, dy: 0).origin)
            }
        }
        DispatchQueue.main.async { fixture.show() }
        _ = Timer.scheduledTimer(withTimeInterval: 50, repeats: false) { _ in exit(0) }
        withExtendedLifetime(fixture) { app.run() }
        exit(0)
    }

    static func run() async throws {
        guard AXIsProcessTrusted(), CGPreflightListenEventAccess(), CGPreflightPostEventAccess(),
              let executable = Bundle.main.executableURL else { throw WindowInputError.permission }
        let editor = Process()
        editor.executableURL = executable
        editor.arguments = ["--selftest", "--disposable-editor"]
        let pipe = Pipe()
        let commands = Pipe()
        editor.standardInput = commands
        editor.standardOutput = pipe
        try editor.run()
        defer { if editor.isRunning { editor.terminate() } }
        let pid = editor.processIdentifier
        var id: CGWindowID?
        try await WindowGuidanceSelftest.ready {
            guard editor.isRunning,
                  let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else { return false }
            let windows = list.filter { $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0[kCGWindowLayer as String] as? Int == 0 }
            id = windows.compactMap { $0[kCGWindowNumber as String] as? CGWindowID }.first {
                guard let rect = WindowInput.bounds(pid, $0) else { return false }
                return rect.width >= 510 && rect.height >= 390
            }
            let active = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
            return id != nil && active
        }
        guard let id, let frame = WindowInput.bounds(pid, id) else {
            throw NativeTaskFixture.Failure.assertion("Missing disposable order")
        }
        try await Task.sleep(for: .milliseconds(250))
        let store = try await WindowGuidanceSelftest.make(ScriptedNativeToolTransport(rounds: []))
        store.activeWindow = UUID()
        guard let origin = store.screenshotTarget(in: store.activeWindow), let route = store.windowGuideRoute else {
            throw WindowInputError.moved
        }
        let session = SharedWindow(origin: origin, route: route, title: "Disposable order", windowID: id, processID: pid)
        session.receive(WindowGuidanceSelftest.view(at: 16))
        defer { session.stop() }
        let probe = WindowInputGuard {}
        try await probe.watch()
        defer { probe.end() }
        let device = WindowControlDevice.mac
        try await device.activate(session, probe)
        func rect(_ x: CGFloat, _ bottom: CGFloat) -> WindowGuideTarget {
            WindowGuideTarget(x: (x - 6) / frame.width, y: 1 - (bottom + 6) / frame.height, width: 12 / frame.width, height: 12 / frame.height)
        }
        let title = rect(65, 334)
        let number = rect(292, 272)
        let steps = [WindowStep(kind: .click, target: title), WindowStep(kind: .type, target: title, value: "Basil"),
                     WindowStep(kind: .key, target: title, value: "tab"), WindowStep(kind: .type, target: number, value: "12"),
                     WindowStep(kind: .key, target: number, value: "save"),
                     WindowStep(kind: .scroll, target: rect(75, 200), value: "down")]
        for step in steps {
            guard editor.isRunning else { throw WindowInputError.moved }
            if step.kind == .type, step.target == title {
                let overlay = WindowStep(kind: .type, target: rect(370, 334), value: "Wrong field")
                do {
                    _ = try device.prepare(session, overlay, probe)
                    throw NativeTaskFixture.Failure.assertion("A search field covered the intended editor")
                } catch WindowInputError.moved {}
            }
            let prepared = try device.prepare(session, step, probe)
            try prepared.execute(probe)
            let changed = try await prepared.verify(probe)
            try WindowGuidanceSelftest.check(changed, "The disposable window did not confirm \(step.kind)")
            print("Verified \(step.result(label: prepared.label))")
        }
        let stale = try device.prepare(session, steps[0], probe)
        try commands.fileHandleForWriting.write(contentsOf: move)
        try await WindowGuidanceSelftest.ready {
            WindowInput.bounds(pid, id) == frame.offsetBy(dx: offset, dy: 0)
        }
        do {
            try stale.execute(probe)
            throw NativeTaskFixture.Failure.assertion("An input was delivered after the editor moved")
        } catch WindowInputError.moved {
            print("Verified that moving the editor stopped pending input.")
        }
        let pending = try device.prepare(session, steps[0], probe)
        let interrupted = ContinuousClock.now
        probe.input(tag: 0)
        do {
            try pending.execute(probe)
            throw NativeTaskFixture.Failure.assertion("An input was delivered after takeover")
        } catch WindowInputError.takeover {}
        let elapsed = interrupted.duration(to: .now).components
        print("Pending input stopped in " + String(Double(elapsed.seconds) * 1e3 + Double(elapsed.attoseconds) / 1e15) + " ms")
        editor.terminate()
        editor.waitUntilExit()
        let report = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        try WindowGuidanceSelftest.check(report == "Saved Basil,12\n", "Expected one saved row")
        print("WINDOW INPUT WALKTHROUGH OK")
    }
}
