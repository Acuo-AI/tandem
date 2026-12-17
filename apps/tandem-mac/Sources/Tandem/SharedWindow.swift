import AppKit
import CryptoKit
@preconcurrency import ScreenCaptureKit
import Vision

struct SharedWindowPixels: Sendable {
    let id = UUID()
    let width: Int
    let height: Int
    let stride: Int
    let bytes: Data

    private var bitmap: CGImage? {
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let provider = CGDataProvider(data: bytes as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: stride, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: info),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        return image
    }

    func imageURL() throws -> String {
        guard let image = bitmap else { throw ScreenshotError.unreadable }
        let screenshot = try ScreenshotImage(bitmap: NSBitmapImageRep(cgImage: image))
        let mime = screenshot.data.starts(with: [0xff, 0xd8]) ? "image/jpeg" : "image/png"
        return "data:" + mime + ";base64," + screenshot.data.base64EncodedString()
    }

    private struct Label {
        let name: String
        let frame: CGRect
    }

    private func labels(magnify: Bool) -> [Label]? {
        guard !Task.isCancelled, let image = bitmap else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = false
        let input = CIImage(cgImage: image)
        let scale = magnify ? CGFloat(min(3, max(1, 4096 / max(width, height)))) : 1
        let scaled = input.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        do { try VNImageRequestHandler(ciImage: scaled).perform([request]) }
        catch { return nil }
        var labels = [Label]()
        for observation in request.results ?? [] {
            guard let line = observation.topCandidates(1).first else { continue }
            line.string.enumerateSubstrings(in: line.string.startIndex..., options: .byWords) { word, range, _, _ in
                guard let word, let box = try? line.boundingBox(for: range)?.boundingBox else { return }
                labels.append(Label(name: word.lowercased(), frame: CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)))
            }
        }
        return labels
    }

    func following(_ target: WindowGuideTarget, from old: Self) -> WindowGuideTarget? {
        guard target.valid, !Task.isCancelled else { return nil }
        if id == old.id { return target }
        let candidate = pixelMatch(target, from: old)
        if Task.isCancelled { return nil }
        let frame = CGRect(x: 0, y: 0, width: 1, height: 1)
        let box = target.rect(in: frame)
        guard let before = old.labels(magnify: candidate == nil), let after = labels(magnify: candidate == nil) else { return nil }
        let inside = before.filter { box.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
        var located = candidate
        if let label = inside.max(by: { $0.name.count < $1.name.count }) {
            let original = before.filter { $0.name == label.name }
            let matches = after.filter { $0.name == label.name }
            if matches.count > original.count { return nil }
            if original.count == 1, matches.count == 1, let match = matches.first {
                if let located {
                    guard located.rect(in: frame).intersects(match.frame) else { return nil }
                } else if label.frame.height > 0 {
                    let ratio = match.frame.height / label.frame.height
                    let moved = WindowGuideTarget(x: match.frame.midX - (label.frame.midX - box.minX) * ratio,
                                                  y: match.frame.midY - (label.frame.midY - box.minY) * ratio,
                                                  width: box.width * ratio, height: box.height * ratio)
                    if moved.valid { located = moved }
                }
            }
        }
        guard let located else { return nil }
        if candidate == nil {
            let region = located.rect(in: frame)
            let words = after.filter { region.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }
            guard !inside.isEmpty, inside.map(\.name) == words.map(\.name) else { return nil }
        }
        let dx = located.x - target.x, dy = located.y - target.y
        let nearby = box.insetBy(dx: -frame.width / 2, dy: -frame.height / 2)
        let counts = Dictionary(grouping: before.filter { $0.frame.intersects(nearby) }, by: \.name)
        let remaining = Dictionary(grouping: after.filter { $0.frame.intersects(nearby) }, by: \.name)
        for label in before where label.name.count > 1 && label.frame.intersects(nearby) && !box.contains(CGPoint(x: label.frame.midX, y: label.frame.midY)) {
            if Task.isCancelled { return nil }
            let shifted = label.frame.offsetBy(dx: dx, dy: dy)
            guard frame.contains(CGPoint(x: shifted.midX, y: shifted.midY)) else { continue }
            if remaining[label.name]?.count == counts[label.name]?.count { continue }
            let candidates = after.filter { $0.name.count > 1 && ($0.frame.intersects(label.frame) || $0.frame.intersects(shifted)) }
            if !candidates.isEmpty && !candidates.contains(where: { $0.name == label.name || $0.name.dropFirst() == label.name }) { return nil }
        }
        return located
    }

    func scrolled(_ target: WindowGuideTarget, from old: Self, direction: String?) -> Bool {
        guard id != old.id, let found = pixelMatch(target, from: old) else { return false }
        let dx = (found.x - target.x) * Double(width)
        let dy = (found.y - target.y) * Double(height)
        switch direction {
        case "down": return dy < -1 && abs(dx) < 1
        case "up": return dy > 1 && abs(dx) < 1
        case "right": return dx < -1 && abs(dy) < 1
        case "left": return dx > 1 && abs(dy) < 1
        default: return false
        }
    }

    private func pixelMatch(_ target: WindowGuideTarget, from old: Self) -> WindowGuideTarget? {
        guard target.valid, old.width == width, old.height == height else { return nil }
        if id == old.id { return target }
        let bounds = target.rect(in: CGRect(x: 0, y: 0, width: width, height: height)).integral
        let x = Int(bounds.minX), y = Int(bounds.minY), w = Int(bounds.width), h = Int(bounds.height)
        guard x >= 0, y >= 0, w > 0, h > 0, x + w <= width, y + h <= height else { return nil }
        return bytes.withUnsafeBytes { current in
            old.bytes.withUnsafeBytes { previous in
                guard let first = previous.baseAddress, let last = current.baseAddress else { return nil }
                let original = first.advanced(by: y * old.stride + x * 4)
                var sample = h / 2
                var mostChanges = 0
                for row in 0..<h {
                    if Task.isCancelled { return nil }
                    let line = original + row * old.stride
                    var changes = 0
                    var color = line.loadUnaligned(as: UInt32.self)
                    for column in 1..<w {
                        let next = line.loadUnaligned(fromByteOffset: column * 4, as: UInt32.self)
                        if next != color { changes += 1 }
                        color = next
                    }
                    if changes > mostChanges { sample = row; mostChanges = changes }
                }
                let signature = original + sample * old.stride
                func unique(in buffer: UnsafeRawPointer, stride: Int) -> (Int, Int)? {
                    var found: (Int, Int)?
                    for top in 0...(height - h) {
                        if Task.isCancelled { return nil }
                        let line = buffer + (top + sample) * stride
                        var start = 0
                        while start <= (width - w) * 4,
                              let hit = memmem(line + start, width * 4 - start, signature, w * 4) {
                            let offset = line.distance(to: UnsafeRawPointer(hit))
                            start = (offset / 4 + 1) * 4
                            guard offset.isMultiple(of: 4) else { continue }
                            let candidate = buffer + top * stride + offset
                            guard (0..<h).allSatisfy({ row in
                                row == sample || memcmp(candidate + row * stride, original + row * old.stride, w * 4) == 0
                            }) else { continue }
                            guard found == nil else { return nil }
                            found = (offset / 4, top)
                        }
                    }
                    return found
                }
                guard unique(in: first, stride: old.stride) != nil, let (left, top) = unique(in: last, stride: stride) else { return nil }
                return WindowGuideTarget(x: Double(left) / Double(width), y: Double(top) / Double(height),
                                         width: target.width, height: target.height)
            }
        }
    }
}

final class SharedWindowFeed: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
    let update: @MainActor @Sendable (SharedWindowPixels?) -> Void

    init(update: @escaping @MainActor @Sendable (SharedWindowPixels?) -> Void) { self.update = update }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        Task { @MainActor in update(nil) }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let status = attachments.first?[.status] as? Int, let state = SCFrameStatus(rawValue: status) else { return }
        if state == .idle || state == .started { return }
        guard state == .complete, let pixels = sampleBuffer.imageBuffer,
              CVPixelBufferGetPixelFormatType(pixels) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(pixels, .readOnly) == kCVReturnSuccess else {
            Task { @MainActor in update(nil) }
            return
        }
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        guard let source = CVPixelBufferGetBaseAddress(pixels) else { return }
        let stride = CVPixelBufferGetBytesPerRow(pixels)
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
        guard width > 0, height > 0, stride >= width * 4 else { return }
        let frame = SharedWindowPixels(width: width, height: height, stride: stride, bytes: Data(bytes: source, count: stride * height))
        Task { @MainActor in update(frame) }
    }
}

struct SharedWindowChoice: Identifiable {
    let id = UUID()
    let filter: SCContentFilter
    let windowID: CGWindowID
    let processID: pid_t
    let bundleID: String
    let title: String

    init?(_ filter: SCContentFilter) {
        guard filter.style == .window, filter.includedWindows.count == 1,
              let window = filter.includedWindows.first, let owner = window.owningApplication,
              filter.contentRect.width > 0, filter.contentRect.height > 0 else { return nil }
        self.filter = filter
        windowID = window.windowID
        processID = owner.processID
        bundleID = owner.bundleIdentifier
        title = window.title.flatMap { $0.isEmpty ? nil : $0 } ?? owner.applicationName
    }
}

struct WindowGuideConsent: Identifiable {
    let choice: SharedWindowChoice
    let origin: ScreenshotTarget
    let route: SharedWindowRoute
    var id: UUID { choice.id }
}

struct SharedWindowRoute: Equatable, Sendable {
    let chat: NativeChatConfig
    let vision: VisionBridgeConfig?

    func destination(attachments: VisionBridgeConfig?) -> String {
        func address(_ url: URL) -> String {
            (url.host() ?? "") + (url.port.map { ":\($0)" } ?? "")
        }
        let service = address(chat.baseURL)
        if let vision, address(vision.baseURL) != service {
            return "Images and question to \(address(vision.baseURL))\nChat to \(service)"
        }
        if let attachments, address(attachments.baseURL) != service {
            return "Window and question to \(service)\nAttached images to \(address(attachments.baseURL))"
        }
        return service
    }
}

struct SharedWindowReference: Codable, Sendable {
    let id: UUID
    let source: Data
    var control: UUID?
    var guardedActions: Set<NativeActionClass>?
    var personalPayment: Bool?

    var needsPersonalPayment: Bool { personalPayment ?? (guardedActions?.contains(.payments) == true) }

    init(conversation: String, windowID: CGWindowID, processID: pid_t) {
        id = UUID()
        let birth = NativeConversationTurn.processBirth(processID) ?? ""
        source = Data(SHA256.hash(data: Data("\(conversation):\(windowID):\(processID):\(birth)".utf8)))
    }
}

@MainActor
final class SharedWindow {
    let inputPID: pid_t
    let inputWindow: CGWindowID
    private(set) var reference: SharedWindowReference
    var id: UUID { reference.id }
    let origin: ScreenshotTarget
    let route: SharedWindowRoute
    let title: String
    private var source: SharedWindowChoice?
    private var stream: SCStream?
    private var feed: SharedWindowFeed?
    private var timer: Task<Void, Never>?
    private var indicator: NSPanel?
    private var movingFrom: (WindowGuideTarget, SharedWindowPixels)?
    private(set) var tracking: Task<Void, Never>?
    private(set) var active = true
    private(set) var current: SharedWindowPixels?
    private(set) var target: WindowGuideTarget?
    var ended: (() -> Void)?
    var captureChanged: (() -> Void)?
    private let bundleID: String
    private var generation: UInt64?
    var canCapture: Bool { ScreenshotPicker.permits(bundleID, since: generation) }

    init(origin: ScreenshotTarget, route: SharedWindowRoute, title: String, windowID: CGWindowID, processID: pid_t,
         bundleID: String = "") {
        self.bundleID = bundleID
        generation = ChromeHost.captureGeneration
        inputPID = processID
        inputWindow = windowID
        reference = SharedWindowReference(conversation: origin.conversation, windowID: windowID, processID: processID)
        self.origin = origin
        self.route = route
        self.title = title
    }

    private var currentRequest: UUID?

    func rememberRequest(_ text: String, id: UUID) {
        currentRequest = id
        let actions = Set(WindowStep.matches(label: "", request: text))
        if actions.contains(.payments) {
            reference.personalPayment = reference.needsPersonalPayment || WindowStep.personalPayment(label: "", request: text, window: title)
        }
        if !actions.isEmpty { reference.guardedActions = (reference.guardedActions ?? []).union(actions) }
    }

    func finishedRequest(_ id: UUID) {
        if currentRequest == id {
            reference.guardedActions = nil
            reference.personalPayment = nil
        }
    }

    func begin(_ choice: SharedWindowChoice) {
        guard active, source == nil else { return }
        source = choice
        timer = Task { [weak self] in
            do {
                while !Task.isCancelled, self?.active == true {
                    self?.refreshCapture()
                    if self?.stream == nil, self?.canCapture == true, let stream = try self?.makeStream(choice) {
                        try await stream.startCapture()
                        guard self?.active == true else { try? await stream.stopCapture(); return }
                    }
                    self?.position()
                    try await Task.sleep(for: .milliseconds(100))
                }
            } catch {
                if !Task.isCancelled { self?.lost() }
            }
        }
    }

    func refreshCapture() {
        guard active, !canCapture else { return }
        if generation != nil {
            generation = nil
            stopStream()
            current = nil
            clear()
            captureChanged?()
        }
        if active, let fresh = ChromeHost.captureGeneration {
            generation = fresh
            reference = SharedWindowReference(conversation: origin.conversation, windowID: inputWindow, processID: inputPID)
            captureChanged?()
        }
    }

    private func makeStream(_ choice: SharedWindowChoice) throws -> SCStream {
        let options = SCStreamConfiguration()
        let size = choice.filter.contentRect.size
        options.width = Int(size.width.rounded(.up))
        options.height = Int(size.height.rounded(.up))
        options.minimumFrameInterval = CMTime(value: 1, timescale: 10)
        options.scalesToFit = true
        options.preservesAspectRatio = false
        options.pixelFormat = kCVPixelFormatType_32BGRA
        options.ignoreShadowsSingleWindow = true
        options.showsCursor = false
        options.includeChildWindows = false
        options.capturesAudio = false
        options.captureMicrophone = false
        let share = id
        let feed = SharedWindowFeed { [weak self] pixels in
            guard self?.id == share else { return }
            self?.receive(pixels)
        }
        let stream = SCStream(filter: choice.filter, configuration: options, delegate: feed)
        try stream.addStreamOutput(feed, type: .screen, sampleHandlerQueue: DispatchQueue(label: "window.observation"))
        self.stream = stream
        self.feed = feed
        return stream
    }

    func receive(_ pixels: SharedWindowPixels?) {
        guard active else { return }
        guard canCapture else { refreshCapture(); return }
        guard let pixels else { lost(); return }
        if let current, current.bytes == pixels.bytes, current.width == pixels.width, current.height == pixels.height { return }
        if let current, let target { movingFrom = (target, current) }
        current = pixels
        guard let (target, previous) = movingFrom else { position(); return }
        tracking?.cancel()
        self.target = nil
        indicator?.orderOut(nil)
        tracking = Task.detached(priority: .userInitiated) { [weak self] in
            let match = pixels.following(target, from: previous)
            await self?.finishTracking(match, observation: pixels.id)
        }
    }

    private func finishTracking(_ match: WindowGuideTarget?, observation: UUID) {
        guard !Task.isCancelled, active, current?.id == observation else { return }
        tracking = nil
        movingFrom = nil
        target = match
        position()
    }

    func show(_ result: WindowGuidance) throws {
        guard active, result.observation == current?.id else { throw WindowGuidance.changed }
        clear()
        target = result.target?.valid == true ? result.target : nil
        position()
    }

    func clear() {
        tracking?.cancel()
        tracking = nil
        movingFrom = nil
        target = nil
        indicator?.orderOut(nil)
    }

    private func stopStream() {
        if let feed, let stream {
            try? stream.removeStreamOutput(feed, type: .screen)
            Task { try? await stream.stopCapture() }
        }
        stream = nil
        feed = nil
    }

    func stop() {
        guard active else { return }
        active = false
        timer?.cancel()
        timer = nil
        captureChanged = nil
        stopStream()
        source = nil
        current = nil
        clear()
        indicator?.close()
        indicator = nil
        ended = nil
    }

    private func lost() {
        guard active else { return }
        let notify = ended
        stop()
        notify?()
    }

    private func position() {
        guard let source, active else { return }
        guard let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]],
              let index = windows.firstIndex(where: { $0[kCGWindowNumber as String] as? CGWindowID == source.windowID &&
                  $0[kCGWindowOwnerPID as String] as? pid_t == source.processID }),
              let bounds = windows[index][kCGWindowBounds as String] as? [String: Any],
              let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary), !frame.isEmpty else {
            lost()
            return
        }
        guard let target else { indicator?.orderOut(nil); return }
        let rect = target.rect(in: frame)
        let own = indicator?.windowNumber
        if windows.prefix(index).contains(where: { info in
            guard info[kCGWindowNumber as String] as? Int != own, let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let other = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return false }
            return other.intersects(rect)
        }) {
            indicator?.orderOut(nil)
            return
        }
        let panel = indicator ?? Self.makeIndicator()
        indicator = panel
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let position = CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height).insetBy(dx: -4, dy: -4)
        if panel.frame != position { panel.setFrame(position, display: true) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private static func makeIndicator() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.isReleasedWhenClosed = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let view = NSView()
        view.wantsLayer = true
        view.layer?.cornerRadius = 8
        view.layer?.borderWidth = 3
        view.layer?.borderColor = NSColor.controlAccentColor.cgColor
        view.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.10).cgColor
        view.setAccessibilityElement(false)
        panel.contentView = view
        return panel
    }
}
