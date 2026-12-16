import AppKit
@preconcurrency import ScreenCaptureKit

struct ScreenshotImage: Identifiable {
    let id = UUID()
    let data: Data
    let image: NSImage

    init(data: Data) throws {
        guard let bitmap = NSBitmapImageRep(data: data) else { throw ScreenshotError.unreadable }
        try self.init(bitmap: bitmap, png: data)
    }

    init(bitmap: NSBitmapImageRep, png: Data? = nil) throws {
        guard var encoded = png ?? bitmap.representation(using: .png, properties: [:]) else {
            throw ScreenshotError.unreadable
        }
        if encoded.count > NativeAttachmentStore.maxBytes {
            guard let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.92]),
                  jpeg.count <= NativeAttachmentStore.maxBytes else {
                throw NativeAttachmentError.overLimit("The screenshot")
            }
            encoded = jpeg
        }
        guard let decoded = NSImage(data: encoded) else { throw ScreenshotError.unreadable }
        data = encoded
        image = decoded
    }
}

enum ScreenshotError: LocalizedError {
    case busy, unavailable, unreadable

    var errorDescription: String? {
        switch self {
        case .busy: "Finish choosing the other screenshot first."
        case .unavailable: "Couldn’t take a screenshot. Try again or check Screen Recording access in System Settings."
        case .unreadable: "Couldn’t read the screenshot. Try selecting the area again."
        }
    }
}

@MainActor
final class ScreenshotPicker: NSObject, SCContentSharingPickerObserver {
    enum Source { case windowOrScreen, area }

    private static weak var active: ScreenshotPicker?
    static var isCapturing: Bool { active != nil }
    private var selecting = false
    private var observing = false
    private var process: Process?
    private var completion: ((Result<ScreenshotImage?, Error>) -> Void)?

    private var windowCompletion: ((Result<SharedWindowChoice?, Error>) -> Void)?

    func chooseWindow(_ completion: @escaping (Result<SharedWindowChoice?, Error>) -> Void) {
        guard Self.active == nil else {
            completion(.failure(ScreenshotError.busy))
            return
        }
        windowCompletion = completion
        start(.windowOrScreen) { _ in }
    }

    func start(_ source: Source, completion: @escaping (Result<ScreenshotImage?, Error>) -> Void) {
        guard Self.active == nil else {
            completion(.failure(ScreenshotError.busy))
            return
        }
        Self.active = self
        VaultPrivacy.hideForCapture()
        self.completion = completion
        switch source {
        case .windowOrScreen:
            let picker = SCContentSharingPicker.shared
            var choices = SCContentSharingPickerConfiguration()
            choices.allowedPickerModes = windowCompletion == nil ? [.singleWindow, .singleDisplay] : [.singleWindow]
            choices.allowsChangingSelectedContent = false
            picker.defaultConfiguration = choices
            observing = true
            selecting = true
            picker.add(self)
            picker.isActive = true
            picker.present()
        case .area:
            selectArea()
        }
    }

    func cancel() {
        if let process, process.isRunning { process.terminate() }
        finish(.success(nil))
    }

    private func finish(_ result: Result<ScreenshotImage?, Error>, window: SharedWindowChoice? = nil) {
        guard Self.active === self else { return }
        if observing {
            let picker = SCContentSharingPicker.shared
            picker.remove(self)
            picker.isActive = false
            observing = false
        }
        selecting = false
        Self.active = nil
        process = nil
        let deliver = completion
        completion = nil
        if let picked = windowCompletion {
            windowCompletion = nil
            picked(result.map { _ in window })
        } else {
            deliver?(result)
        }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in
            if selecting { finish(.success(nil)) }
        }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor in
            if selecting { finish(.failure(ScreenshotError.unavailable)) }
        }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        Task { @MainActor in
            guard selecting else { return }
            selecting = false
            if windowCompletion != nil {
                guard let choice = SharedWindowChoice(filter) else {
                    finish(.failure(ScreenshotError.unavailable))
                    return
                }
                finish(.success(nil), window: choice)
                return
            }
            let size = filter.contentRect.size
            let scale = CGFloat(filter.pointPixelScale)
            guard filter.style == .window || filter.style == .display,
                  size.width > 0, size.height > 0, scale > 0 else {
                finish(.failure(ScreenshotError.unavailable))
                return
            }
            let config = SCStreamConfiguration()
            config.width = Int((size.width * scale).rounded(.up))
            config.height = Int((size.height * scale).rounded(.up))
            config.showsCursor = false
            config.ignoreShadowsSingleWindow = true
            config.includeChildWindows = false
            do {
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                guard Self.active === self else { return }
                finish(Result { try ScreenshotImage(bitmap: NSBitmapImageRep(cgImage: image)) })
            } catch {
                finish(.failure(ScreenshotError.unavailable))
            }
        }
    }

    static func areaResult(bytes: Data?, problem: Bool) -> Result<ScreenshotImage?, Error> {
        if let bytes { return Result { try ScreenshotImage(data: bytes) } }
        return problem ? .failure(ScreenshotError.unavailable) : .success(nil)
    }

    private func selectArea() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let file = directory.appendingPathComponent("selection.png")
        let task = Process()
        let errors = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-i", "-s", "-x", "-t", "png", file.path]
        task.standardError = errors
        task.standardOutput = FileHandle.nullDevice
        task.terminationHandler = { [weak self] finished in
            let problem = !errors.fileHandleForReading.readDataToEndOfFile().isEmpty
            let bytes = finished.terminationStatus == 0 ? try? Data(contentsOf: file) : nil
            try? FileManager.default.removeItem(at: directory)
            Task { @MainActor in
                guard let self, Self.active === self else { return }
                self.finish(Self.areaResult(bytes: bytes, problem: problem))
            }
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch {
            finish(.failure(ScreenshotError.unavailable))
            return
        }
        do {
            process = task
            try task.run()
        } catch {
            try? FileManager.default.removeItem(at: directory)
            finish(.failure(ScreenshotError.unavailable))
        }
    }
}
