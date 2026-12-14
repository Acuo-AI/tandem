import Foundation

enum DocumentEditOutcome: Equatable, Sendable {
    case saved(ArtifactVersion)
    case unchanged
    case changed
    case failed
}

enum DocumentEditError: Error {
    case missing
}

enum DocumentEditCopy {
    static let edit = "Edit"
    static let save = "Save"
    static let cancel = "Cancel"
    static let writing = "Still being written"
    static let revising = "Being revised"
    static let stopped = "Stopped before it finished"
    static let unsaved = "Not in Library yet"
    static let changedLine = "This document changed while you were editing."
    static let saveMine = "Save mine as newest"
    static let discardMine = "Discard mine"
    static let failedLine = "Couldn't save. Your text is still here."
    static let libraryEdited = ", edited by you"

    static func editor(_ title: String) -> String { "\(title), editing" }
}

enum DocumentEditAccess: Equatable {
    case ready(artifactID: String, versionID: String)
    case writing
    case revising
    case stopped
    case unsaved

    var reason: String? {
        switch self {
        case .ready: nil
        case .writing: DocumentEditCopy.writing
        case .revising: DocumentEditCopy.revising
        case .stopped: DocumentEditCopy.stopped
        case .unsaved: DocumentEditCopy.unsaved
        }
    }

    static func revising(_ artifactID: String, asked: [[UUID]], target: (UUID) -> String?) -> Bool {
        asked.contains { $0.lazy.compactMap(target).first == artifactID }
    }

    static func stillWriting(_ reference: NativeTaskReference) -> Bool {
        !(reference.snapshot?.state.isTerminal ?? false) && !reference.cancelRequested
            && reference.deliveryState != .rejected && reference.replacedBy == nil
    }
}

struct DocumentEditing {
    let access: DocumentEditAccess
    let artifactID: String?
    let save: @MainActor (_ text: String, _ from: String, _ force: Bool) -> DocumentEditOutcome
}

@MainActor
final class DocumentEdits: ObservableObject {
    struct Held: Equatable {
        var text: String
        var from: String
        var changed = false
        var failed = false
    }

    static let shared = DocumentEdits()

    @Published private(set) var held: [String: Held] = [:]

    func begin(artifactID: String, text: String, from: String) {
        guard held[artifactID] == nil else { return }
        held[artifactID] = Held(text: text, from: from)
    }

    func update(artifactID: String, text: String) {
        guard var current = held[artifactID] else { return }
        current.text = text
        current.failed = false
        held[artifactID] = current
    }

    func markChanged(artifactID: String) {
        held[artifactID]?.changed = true
    }

    func markFailed(artifactID: String) {
        held[artifactID]?.failed = true
    }

    func discard(artifactID: String) {
        held[artifactID] = nil
    }
}

@MainActor
enum DocumentEditNewest {
    static var cached: (record: ArtifactRecord, id: String)?
    static var revising: (artifactID: String, asked: [[UUID]], running: [UUID], found: Bool)?
}

extension ChatStore {
    func saveDocumentEdit(artifactID: String, text: String, from versionID: String, force: Bool) -> DocumentEditOutcome {
        guard let artifactRepository,
              let outcome = try? artifactRepository.saveDocumentEdit(artifactID: artifactID, text: text, from: versionID, force: force)
        else { return .failed }
        if case .saved = outcome {
            reloadArtifacts()
            DocumentEdits.shared.discard(artifactID: artifactID)
        }
        return outcome
    }

    func documentEditing(_ document: WorkDocument) -> DocumentEditing {
        let source = openWorkDocument.map { workDocumentSource($0) }
        let record = source?.record
        let id = record?.id
        let access = documentEditAccess(document, reference: source?.reference, record: record)
        return DocumentEditing(access: access, artifactID: id, save: { [weak self] text, from, force in
            guard let self, let id else { return .failed }
            return self.saveDocumentEdit(artifactID: id, text: text, from: from, force: force)
        })
    }

    func documentEditAccess(_ document: WorkDocument, reference: NativeTaskReference?, record: ArtifactRecord?) -> DocumentEditAccess {
        guard document.finished else {
            return reference.map(DocumentEditAccess.stillWriting) == true ? .writing : .stopped
        }
        guard let record, record.kind == .document, record.versionCount > 0, let newest = newestDocumentVersion(record) else { return .unsaved }
        return documentRevisionInFlight(record.id) ? .revising : .ready(artifactID: record.id, versionID: newest)
    }

    func newestDocumentVersion(_ record: ArtifactRecord) -> String? {
        if let cached = DocumentEditNewest.cached, cached.record == record { return cached.id }
        let id = artifactVersions(record.id).last?.id
        DocumentEditNewest.cached = id.map { (record, $0) }
        return id
    }

    func documentRevisionInFlight(_ artifactID: String) -> Bool {
        let turns = conversationTurns.filter { $0.state == .pending || $0.state == .running }
        let workers = ["document", NativeSchedule.companionWorkerType]
        let tasks = nativeTaskReferences.filter {
            workers.contains($0.createRequest.workerType) && DocumentEditAccess.stillWriting($0)
        }
        let asked = turns.map { [$0.assistantMessageID, $0.userMessageID] }
            + tasks.map { [$0.origin.assistantMessageID, $0.origin.userMessageID] }
        let running = turns.filter { $0.state == .running }.map(\.id)
        if let cached = DocumentEditNewest.revising, cached.artifactID == artifactID, cached.asked == asked, cached.running == running {
            return cached.found
        }
        let found = DocumentEditAccess.revising(artifactID, asked: asked) { self.artifactRevisionTarget(messageID: $0.uuidString) }
        DocumentEditNewest.revising = (artifactID, asked, running, found)
        return found
    }
}
