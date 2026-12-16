import Foundation

@MainActor
struct WindowDictation {
    enum Phase {
        case starting, listening, finishing
    }

    let id = UUID()
    let share: UUID
    let source: any WindowSpeechSource
    var work: Task<Void, Never>?
    var phase = Phase.starting
    var finalized = ""
    var partial = ""

    var preview: String { Self.join(finalized, partial) }

    var status: String {
        switch phase {
        case .starting: "Preparing dictation on this Mac"
        case .listening: "Listening on this Mac"
        case .finishing: "Finishing dictation"
        }
    }

    static func join(_ previous: String, _ text: String) -> String {
        guard let last = previous.last, let first = text.first, !last.isWhitespace, !first.isWhitespace,
              !first.isPunctuation else { return previous + text }
        return previous + " " + text
    }
}

extension ChatStore {
    func dictate(in session: SharedWindow, using source: any WindowSpeechSource = WindowMicrophone()) {
        guard sharedWindow === session, sharingIsCurrent(session.id, in: selectedID) else { return }
        if let current = windowDictation {
            if current.phase == .listening {
                windowDictation?.phase = .finishing
                current.source.finish()
            } else {
                cancelWindowDictation()
            }
            return
        }
        let pending = conversationTurns.filter { $0.sharedWindowID == session.id && ($0.state == .pending || $0.state == .running) }
        if windowControl?.owner != nil || pending.contains(where: { $0.sharedWindow?.control != nil }) {
            endWindowControl()
        }
        for turn in pending where turn.sharedWindow?.control == nil {
            stopAnswer(turn.assistantMessageID, by: .person)
        }
        guard sharedWindow === session, sharingIsCurrent(session.id, in: selectedID) else { return }
        let recording = WindowDictation(share: session.id, source: source)
        let id = recording.id
        windowSpeechError = nil
        windowDictation = recording
        windowDictation?.work = Task { [weak self] in
            do {
                try Task.checkCancellation()
                try await source.listen { [weak self] event in self?.receiveDictation(event, id: id) }
                self?.finishDictation(id)
            } catch {
                self?.finishDictation(id, error: error as? WindowSpeechProblem ?? .unavailable)
            }
        }
    }

    func cancelWindowDictation() {
        guard let current = windowDictation else { return }
        windowDictation = nil
        current.work?.cancel()
        current.source.cancel()
    }

    private func receiveDictation(_ event: WindowSpeechEvent, id: UUID) {
        guard let current = windowDictation, current.id == id else { return }
        guard sharingIsCurrent(current.share, in: selectedID) else { cancelWindowDictation(); return }
        switch event {
        case .listening:
            if current.phase == .starting { windowDictation?.phase = .listening }
        case .words(let text, let final):
            if final {
                windowDictation?.finalized = WindowDictation.join(current.finalized, text)
                windowDictation?.partial = ""
            } else {
                windowDictation?.partial = text
            }
        }
    }

    private func finishDictation(_ id: UUID, error: WindowSpeechProblem? = nil) {
        guard let current = windowDictation, current.id == id else { return }
        windowDictation = nil
        guard sharingIsCurrent(current.share, in: selectedID) else { return }
        if let error {
            windowSpeechError = error
            return
        }
        let text = current.finalized.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { draft = WindowDictation.join(draft, text) }
        windowSpeechError = text.isEmpty ? .empty : nil
    }
}
