import Foundation

struct NativeToolEvalMemoryAskRun: Codable, Equatable, Sendable {
    let run: Int
    var cards: [String] = []
    var line: String?
    var problem: String?
    var ended: Bool { !cards.isEmpty || line != nil }
}

@MainActor
enum NativeToolEvalMemoryAsk {
    static let flag = "--memory-ask"
    static let request = "remember that my dog is named Biscuit"

    static func line(_ state: NativeMemoryServiceState) -> String? {
        switch state {
        case .notice(let text), .retrievalUnavailable(let text), .failed(let text): return text
        case .unreachable: return MemoryScreenCopy.unreachable
        default: return nil
        }
    }

    static func once(_ index: Int, driver: NativeToolEvalLiveDriver) async -> NativeToolEvalMemoryAskRun {
        var result = NativeToolEvalMemoryAskRun(run: index)
        let sandbox: NativeToolEvalSandbox
        let repository: LocalChatRepository
        do {
            sandbox = try NativeToolEvalSandbox.make()
            repository = try LocalChatRepository(url: sandbox.database, artifactDirectory: sandbox.artifacts, projectsDirectory: sandbox.projects)
        } catch {
            result.problem = "the scratch store could not be set up"
            return result
        }
        defer { sandbox.remove() }
        defer { try? repository.database.close() }
        var settings = NativeMemorySettings.fresh
        settings.enabled = true
        settings.extractionModel = driver.model
        let service = NativeMemoryService(configuration: NativeMemoryServiceConfiguration(
            baseURL: driver.base, apiKey: driver.key, embeddingsModel: "", extractionModel: driver.model), session: driver.session)
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository,
                              nativeMemorySettings: settings, nativeMemoryService: service)
        store.requestMemoryChange(request)
        let settled = await NativeToolEvalRunner.wait(driver.turnDeadline) { store.memoryServiceState != .indexing }
        guard settled else {
            result.problem = "the request did not finish in time"
            return result
        }
        result.cards = store.memoryProposals.map { $0.title + ": " + $0.details.joined(separator: "; ") }
        if result.cards.isEmpty { result.line = line(store.memoryServiceState) }
        if !result.ended { result.problem = "it ended with no card and no line: \(store.memoryServiceState)" }
        return result
    }

    static func live(driver: NativeToolEvalLiveDriver, arguments: [String], out: String) async -> Int32 {
        setlinebuf(stdout)
        let runs = NativeToolEval.value("--runs", in: arguments).flatMap { Int($0) } ?? 1
        let folder = NativeToolEvalFiles.absolute(URL(fileURLWithPath: out, isDirectory: true))
        do { _ = try NativeToolEvalFiles.reserve(in: folder) } catch {
            print("tool-eval: the report could not be started in \(folder.path): \(error.localizedDescription)")
            return 2
        }
        var results: [NativeToolEvalMemoryAskRun] = []
        for index in 1...max(runs, 1) {
            let result = await once(index, driver: driver)
            results.append(result)
            let outcome = result.cards.isEmpty ? "line: " + (result.line ?? "none") : "card: " + result.cards.joined(separator: " | ")
            print("tool-eval: run \(index) " + (result.ended ? "ended" : "silent") + (result.problem.map { " (" + $0 + ")" } ?? "") + " " + outcome)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try? encoder.encode(results).write(to: folder.appendingPathComponent("memory-ask.json"))
        }
        let cards = results.filter { !$0.cards.isEmpty }.count
        let lines = results.filter { $0.cards.isEmpty && $0.line != nil }.count
        print("tool-eval: \(cards) of \(results.count) runs gave a card to review, \(lines) gave a plain line, \(results.count - cards - lines) ended silently. Report in \(folder.path)")
        return cards + lines == results.count ? 0 : 3
    }
}
