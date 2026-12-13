import Foundation

@MainActor
enum NativeToolEvalStopPartway {
    static let flag = "--stop-after-sections"
    static let retryFlag = "--retry-after-stop"
    private(set) static var sections: Int?
    private(set) static var retries = false

    @discardableResult
    static func choose(_ arguments: [String]) -> String? {
        retries = arguments.contains(retryFlag)
        guard arguments.contains(flag) else {
            sections = nil
            return retries ? "\(retryFlag) needs \(flag) to say when to stop the document." : nil
        }
        guard let raw = NativeToolEval.value(flag, in: arguments), let count = Int(raw), count >= 1 else {
            sections = nil
            return "\(flag) takes how many written sections to wait for before stopping a document, 1 or more."
        }
        sections = count
        return nil
    }

    static func written(_ checkpoint: NativeTaskCheckpoint?) -> Int {
        checkpoint.map(WorkDocument.writtenSections) ?? 0
    }

    static func written(_ reference: NativeTaskReference, _ repository: LocalChatRepository) -> Int {
        let projections = repository as any NativeTaskProjectionRepository
        let snapshot = (try? projections.taskProjection(id: reference.id))?.snapshot ?? reference.snapshot
        return written(snapshot?.checkpoint)
    }

    static func stop(_ store: ChatStore, repository: LocalChatRepository, conversationID: String, until end: ContinuousClock.Instant,
                     after count: Int? = sections) async -> UUID? {
        guard let count else { return nil }
        while ContinuousClock.now < end {
            store.reloadNativeTaskReferences()
            let references = (try? repository.taskReferences(conversationID: conversationID)) ?? []
            let writing = references.filter {
                $0.createRequest.workerType == "document" && NativeToolEvalRunner.state($0, repository)?.isTerminal != true
            }
            if let ready = writing.first(where: { written($0, repository) >= count }) {
                store.cancelNativeTask(ready.id.uuidString)
                print("tool-eval: asked a document to stop after \(written(ready, repository)) written sections")
                return ready.id
            }
            if !references.isEmpty, writing.isEmpty { return nil }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return nil
    }

    static func ended(_ store: ChatStore, repository: LocalChatRepository, conversationID: String, until end: ContinuousClock.Instant) async -> Bool {
        while true {
            store.reloadNativeTaskReferences()
            let references = (try? repository.taskReferences(conversationID: conversationID)) ?? []
            if !references.isEmpty, references.allSatisfy({ NativeToolEvalRunner.state($0, repository)?.isTerminal == true }) { return true }
            guard ContinuousClock.now < end else { return false }
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    static func library(_ repository: LocalChatRepository) -> [(version: ArtifactVersion, text: String)] {
        guard let records = try? repository.listArtifacts() else { return [] }
        return records.flatMap { record in
            ((try? repository.artifactVersions(record.id)) ?? []).map { version in
                let data = (try? Data(contentsOf: repository.artifactDirectory.appendingPathComponent(version.fileName))) ?? Data()
                return (version, String(decoding: data, as: UTF8.self))
            }
        }
    }

    static func report(_ repository: LocalChatRepository, before: [(version: ArtifactVersion, text: String)], asked: UUID) {
        let after = library(repository)
        let entries = Set(after.map(\.version.artifactID)).count
        let finished = after.last { $0.version.details.unfinished != true }
        let kept = before.last.map { partial in
            partial.text.components(separatedBy: "\n\n").filter { !$0.hasPrefix("#") && !$0.isEmpty }.allSatisfy { finished?.text.contains($0) == true }
        } ?? false
        let state = (try? repository.taskReference(id: asked)).flatMap { NativeToolEvalRunner.state($0, repository) }
        let line: [String: Any] = ["entriesBefore": Set(before.map(\.version.artifactID)).count, "entriesAfter": entries,
                                   "versionsAfter": after.count, "finished": finished != nil, "writtenSectionsKept": kept,
                                   "workState": state?.rawValue ?? "unknown"]
        if let data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) {
            print("tool-eval-document-retry " + String(decoding: data, as: UTF8.self))
        }
    }

    static func delivery(_ store: ChatStore, repository: LocalChatRepository, conversationID: String,
                         deadline: Duration) async -> (settled: Bool, stopped: Bool) {
        let end = ContinuousClock.now.advanced(by: deadline)
        if let asked = await stop(store, repository: repository, conversationID: conversationID, until: end) {
            let settled = await ended(store, repository: repository, conversationID: conversationID, until: end)
            let references = (try? repository.taskReferences(conversationID: conversationID)) ?? []
            if references.first(where: { $0.id == asked }).map({ NativeToolEvalRunner.state($0, repository) == .canceled }) == true {
                guard retries else { return (settled, true) }
                let partial = library(repository)
                store.retryNativeTask(asked.uuidString)
                print("tool-eval: pressed Retry on the stopped document")
                while ContinuousClock.now < end {
                    store.reloadNativeTaskReferences()
                    let current = (try? repository.taskReference(id: asked)).flatMap { NativeToolEvalRunner.state($0, repository) }
                    if current != .canceled { break }
                    try? await Task.sleep(for: .milliseconds(200))
                }
                let left = max(Duration.zero, ContinuousClock.now.duration(to: end))
                let delivered = await NativeToolEvalRunner.awaitDelivery(store, repository: repository, conversationID: conversationID, deadline: left)
                report(repository, before: partial, asked: asked)
                return (delivered, false)
            }
            print("tool-eval: the document was not stopped, so the run waits for it as usual")
        }
        let left = max(Duration.zero, ContinuousClock.now.duration(to: end))
        return (await NativeToolEvalRunner.awaitDelivery(store, repository: repository, conversationID: conversationID, deadline: left), false)
    }
}
