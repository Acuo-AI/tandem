import AVFoundation
import Speech

enum WindowSpeechProblem: Error, LocalizedError {
    case access, device, unavailable, empty

    var errorDescription: String? {
        switch self {
        case .access: "Allow microphone access for Tandem in System Settings."
        case .device: "Check your microphone and try again."
        case .unavailable: "Dictation is unavailable on this Mac. You can still type."
        case .empty: "I didn't hear any words. Try again or type your message."
        }
    }
}

enum WindowSpeechEvent: Sendable {
    case listening
    case words(String, final: Bool)
}

@MainActor
protocol WindowSpeechSource: AnyObject {
    func listen(_ report: @escaping @MainActor (WindowSpeechEvent) -> Void) async throws
    func finish()
    func cancel()
}

final class WindowAudioInput: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let continuation: AsyncThrowingStream<AnalyzerInput, Error>.Continuation

    init(from source: AVAudioFormat, to target: AVAudioFormat,
         continuation: AsyncThrowingStream<AnalyzerInput, Error>.Continuation) throws {
        guard source.sampleRate > 0, source.channelCount > 0,
              let converter = AVAudioConverter(from: source, to: target) else { throw WindowSpeechProblem.device }
        self.converter = converter
        self.continuation = continuation
    }

    func receive(_ buffer: AVAudioPCMBuffer) {
        let format = converter.outputFormat
        let size = ceil(Double(buffer.frameLength) * format.sampleRate / converter.inputFormat.sampleRate)
        guard buffer.format == converter.inputFormat, size > 0,
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(size)) else {
            continuation.finish(throwing: WindowSpeechProblem.device)
            return
        }
        var error: NSError?
        var supplied = false
        let status = converter.convert(to: output, error: &error) { _, state in
            if supplied {
                state.pointee = .noDataNow
                return nil
            }
            supplied = true
            state.pointee = .haveData
            return buffer
        }
        if status == .error || error != nil {
            continuation.finish(throwing: WindowSpeechProblem.device)
        } else if output.frameLength > 0 {
            continuation.yield(AnalyzerInput(buffer: output))
        }
    }
}

@MainActor
final class WindowMicrophone: WindowSpeechSource {
    private var engine: AVAudioEngine?
    private var analyzer: SpeechAnalyzer?
    private var monitor: Task<Void, Never>?
    private let audio = AsyncThrowingStream<AnalyzerInput, Error>.makeStream()
    private var canceled = false
    private var failure: WindowSpeechProblem?

    func listen(_ report: @escaping @MainActor (WindowSpeechEvent) -> Void) async throws {
        try Task.checkCancellation()
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw WindowSpeechProblem.access }
        try Task.checkCancellation()
        guard let locale = await DictationTranscriber.supportedLocale(equivalentTo: .current) else {
            throw WindowSpeechProblem.unavailable
        }
        let module = DictationTranscriber(locale: locale, preset: .progressiveLongDictation)
        try Task.checkCancellation()
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try await request.downloadAndInstall()
        }
        try Task.checkCancellation()
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
            throw WindowSpeechProblem.unavailable
        }
        let analyzer = SpeechAnalyzer(modules: [module])
        self.analyzer = analyzer
        defer { cancel() }
        try await analyzer.prepareToAnalyze(in: format)
        try Task.checkCancellation()
        guard !canceled, AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { throw WindowSpeechProblem.access }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let source = input.outputFormat(forBus: 0)
        let sink = try WindowAudioInput(from: source, to: format, continuation: audio.continuation)
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { @Sendable buffer, _ in
            sink.receive(buffer)
        }
        self.engine = engine
        do { try engine.start() }
        catch { throw WindowSpeechProblem.device }
        let changes = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            Task { @MainActor in
                if self?.engine != nil { self?.stopAudio(.device) }
            }
        }
        defer { NotificationCenter.default.removeObserver(changes) }
        report(.listening)
        monitor = Task { [weak self] in
            while let engine = self?.engine, !Task.isCancelled {
                if AVCaptureDevice.authorizationStatus(for: .audio) != .authorized {
                    self?.stopAudio(.access)
                    return
                }
                if !engine.isRunning {
                    self?.stopAudio(.device)
                    return
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        let results = Task { @MainActor [weak self] in
            do {
                for try await result in module.results {
                    try Task.checkCancellation()
                    guard let self, failure == nil, !canceled else { return }
                    report(.words(String(result.text.characters), final: result.isFinal))
                }
            } catch {
                self?.stopAudio(.unavailable)
                throw error
            }
        }
        defer { results.cancel() }
        if let end = try await analyzer.analyzeSequence(audio.stream) {
            try await analyzer.finalizeAndFinish(through: end)
        } else {
            await analyzer.cancelAndFinishNow()
            throw WindowSpeechProblem.empty
        }
        try await results.value
        if let failure { throw failure }
    }

    private func stopAudio(_ failure: WindowSpeechProblem? = nil) {
        if let failure, self.failure == nil { self.failure = failure }
        monitor?.cancel()
        monitor = nil
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        engine = nil
        audio.continuation.finish(throwing: failure)
    }

    func finish() { stopAudio() }

    func cancel() {
        canceled = true
        stopAudio()
        if let analyzer {
            self.analyzer = nil
            Task { await analyzer.cancelAndFinishNow() }
        }
    }
}
