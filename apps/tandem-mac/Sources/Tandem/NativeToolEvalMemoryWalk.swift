import Foundation

struct NativeToolEvalMemoryStep: Codable, Equatable, Sendable {
    let said: String
    let wantsMemory: Bool
    var reply = ""
    var saved: [String] = []
    var shown: [String] = []
    var right: Bool { wantsMemory ? !saved.isEmpty && !shown.isEmpty : saved.isEmpty && shown.isEmpty }
}

struct NativeToolEvalMemoryRun: Codable, Equatable, Sendable {
    let run: Int
    var steps: [NativeToolEvalMemoryStep] = []
    var problem: String?
    var passed: Bool { problem == nil && !steps.isEmpty && steps.allSatisfy(\.right) }
}

@MainActor
enum NativeToolEvalMemoryWalk {
    static let flag = "--memory-walk"
    static let fact = "Name: Biscuit"

    static func memories(_ message: Message) -> [String] {
        message.sources.filter { NativeMemoryCitation.recordID($0.url) != nil }.map(\.title)
    }

    static func step(_ said: String, wantsMemory: Bool, store: ChatStore, repository: LocalChatRepository, id: String,
                     deadline: Duration) async -> NativeToolEvalMemoryStep? {
        var step = NativeToolEvalMemoryStep(said: said, wantsMemory: wantsMemory)
        guard let reply = await NativeToolEvalCompaction.say(said, store: store, repository: repository, id: id, deadline: deadline),
              let message = store.conversations.first(where: { $0.id == id })?.messages.last(where: { $0.role == .assistant }) else { return nil }
        step.reply = reply
        step.saved = memories(message)
        step.shown = AssistantBody.listedSources(message).filter { NativeMemoryCitation.recordID($0.url) != nil }.map(\.title)
        return step
    }

    static func once(_ index: Int, driver: NativeToolEvalLiveDriver) async -> NativeToolEvalMemoryRun {
        var result = NativeToolEvalMemoryRun(run: index)
        let sandbox: NativeToolEvalSandbox
        let repository: LocalChatRepository
        do {
            sandbox = try NativeToolEvalSandbox.make()
            repository = try LocalChatRepository(url: sandbox.database, artifactDirectory: sandbox.artifacts, projectsDirectory: sandbox.projects)
            try repository.saveMemory(SelfTest.memoryFixtureRecord("my-dog", title: "My dog", details: [fact], now: Date()),
                                      decision: .accepted, note: "memory walkthrough")
        } catch {
            result.problem = "the scratch store could not be set up"
            return result
        }
        defer { sandbox.remove() }
        defer { try? repository.database.close() }
        let evalCase = NativeToolEvalCase(id: "memory-walk", group: .document, positive: true, said: "What's my dog's name?",
                                          expectation: NativeToolEvalExpectation())
        let capture = NativeToolEvalCapture(driver.transport(for: evalCase, run: index, sharedFolder: nil))
        let store = NativeToolEvalRunner.makeStore(driver, evalCase: evalCase, repository: repository, capture: capture, sandbox: sandbox)
        defer { store.conversationTurnLoop?.cancel() }
        var settings = NativeMemorySettings.fresh
        settings.enabled = true
        store.updateNativeMemory(settings: settings, service: nil)
        let walk: [[(String, Bool)]] = [
            [("What's my dog's name?", true), ("and how old do you think he is?", true), ("thanks", false)],
            [("Give me a tip for sourdough starters.", false)],
        ]
        for chat in walk {
            store.newConversation()
            guard let id = store.selectedID else {
                result.problem = "no conversation could be opened"
                return result
            }
            for (said, wanted) in chat {
                guard let step = await step(said, wantsMemory: wanted, store: store, repository: repository, id: id, deadline: driver.turnDeadline) else {
                    result.problem = "no finished reply to: " + said
                    return result
                }
                result.steps.append(step)
            }
        }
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
        do { _ = try await driver.client(driver.plain).discoverModels() } catch {
            print("tool-eval: the model could not be reached: " + NativeToolEvalErrors.describe(error))
            return 4
        }
        var results: [NativeToolEvalMemoryRun] = []
        for index in 1...max(runs, 1) {
            let result = await once(index, driver: driver)
            results.append(result)
            let line = result.steps.map { "\($0.said) -> saved \($0.saved) shown \($0.shown)" }.joined(separator: " | ")
            print("tool-eval: run \(index) " + (result.passed ? "pass" : "fail") + (result.problem.map { ": " + $0 } ?? "") + " " + line)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try? encoder.encode(results).write(to: folder.appendingPathComponent("memory-walk.json"))
        }
        let passed = results.filter(\.passed).count
        print("tool-eval: \(passed) of \(results.count) runs showed memory exactly where it belonged. Report in \(folder.path)")
        return passed == results.count ? 0 : 3
    }
}
