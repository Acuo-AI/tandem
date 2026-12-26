import Foundation

enum NativeWorkerSnapshot {
    struct Unreadable: Error {}

    enum Reader: String, Codable, Sendable {
        case companion = "companion/1"
        case delegated = "delegated/1"
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw Unreadable() }
    }

    static func companion(_ data: Data) throws -> NativeCompanionCheckpoint {
        if data == NativeTaskStore.emptyObject { return NativeCompanionCheckpoint() }
        let saved = try decode(NativeCompanionCheckpoint.self, from: data)
        if let reader = saved.workerReader {
            guard (reader == .delegated) == (saved.usesHistory == true),
                  reader == .delegated || saved.historyRevision == nil else { throw Unreadable() }
        }
        return saved
    }

    static func reader(for saved: NativeCompanionCheckpoint) -> Reader {
        if let reader = saved.workerReader { return reader }
        if saved.usesHistory == true || saved.historyRevision != nil { return .delegated }
        if !saved.transcript.isEmpty || saved.pending != nil || saved.rounds > 0 ||
            saved.calls > 0 || !saved.effects.isEmpty || saved.threadID != nil { return .companion }
        return .delegated
    }
}
