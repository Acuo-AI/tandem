import Foundation

extension NativeToolEval {
    static func companionResearchChecks() async throws {
        typealias C = NativeToolEvalCompanionResearch
        typealias Seen = NativeToolEvalCompanionResearchSeen
        typealias S = NativeToolEvalCompanionStandIn
        let ready = NativeToolEvalCases.ready([.companionHistory], live: true)
        let others = Set(NativeToolEvalGroup.allCases).subtracting([.companionHistory])
        let script = NativeToolEvalCases.script(C.id, shared: probeRoot)
        let opening = script?.rounds.first?.first?.toolCalls.first
        try require(ready.map(\.id) == [C.id, C.noFilesID] && ready.last?.said == C.said + " Do not write any files." && !liveGroups.contains(.companionHistory)
                    && NativeToolEvalCases.ready(others, live: true).allSatisfy { $0.id != C.id && $0.id != C.noFilesID }
                    && NativeToolEvalCases.picked(ready, ids: [C.id]).cases.map(\.id) == [C.id]
                    && ready.first?.said == C.said && ready.first?.noOutputCap == true
                    && opening?.name == NativeTaskTools.toolName && opening?.arguments.contains("\"" + NativeToolEvalWorkKind.research.rawValue + "\"") == true,
                    "companion research: the case runs only in its own group, sends the saved request word for word and has a fixture script that starts research")

        try require(C.historyFile([:]) == nil && C.historyFile([C.historySetting: "  "]) == nil
                    && C.historyFile([C.historySetting: "/eval/history.json"])?.path == "/eval/history.json",
                    "companion research: the saved conversation is read only from the path its setting names")

        let report = "A finished report."
        let wrapped = NativeTaskDelivery.modelText(report)
        let sample: [[String: Any]] = [
            ["role": "system", "content": "Ground rules"],
            ["role": "assistant", "content": "Hello again."],
            ["role": "user", "content": "Search for the forecast."],
            ["role": "assistant", "content": "", "tool_calls": [["id": "call-1", "type": "function",
                                                                 "function": ["name": NativeWebTools.searchToolName, "arguments": "{\"query\":\"forecast\"}"]]]],
            ["role": "tool", "tool_call_id": "call-1", "content": "{\"results\":[]}"],
            ["role": "assistant", "content": "", "tool_calls": [["id": "call-2", "type": "function",
                                                                 "function": ["name": NativeWebTools.fetchToolName, "arguments": "{}"]]]],
            ["role": "tool", "tool_call_id": "call-2", "content": "{\"error\":\"The page answered HTTP 404\"}"],
            ["role": "assistant", "content": "Dry and sunny."],
            ["role": "assistant", "content": wrapped],
            ["role": "user", "content": C.said],
        ]
        guard let parsed = C.replay(try JSONSerialization.data(withJSONObject: ["model": "fixture-model", "messages": sample])),
              let bare = C.replay(try JSONSerialization.data(withJSONObject: sample)) else {
            throw NativeToolEvalError.check("companion research: a saved request and a bare message list both read back")
        }
        try require(C.replay(Data("not json".utf8)) == nil, "companion research: a file that is not JSON is refused")
        try require(parsed.messages.map(\.role) == [.assistant, .user, .assistant, .assistant] && bare.messages.map(\.text) == parsed.messages.map(\.text)
                    && parsed.toolCalls == 2 && parsed.dropped == 2 && parsed.finalRequest == C.said,
                    "companion research: the system message and the final request are left out and every other turn is kept in order")
        let looked = parsed.messages[2]
        try require(looked.text == "Dry and sunny." && looked.toolActivities.map(\.round) == [1, 2]
                    && looked.toolActivities.map(\.toolID) == [NativeWebTools.searchToolID, NativeWebTools.fetchToolID]
                    && looked.toolActivities.map(\.state) == [.succeeded, .failed]
                    && looked.toolActivities.map(\.id) == ["call-1", "call-2"] && looked.toolActivities.first?.result == "{\"results\":[]}",
                    "companion research: tool rounds are saved on the reply that followed them, with their calls, results and order")
        let result = parsed.messages[3]
        try require(result.contentType == .deliveredResult && result.text == report && result.delivery?.isResult == true
                    && NativeTurnHistoryMessage(result).text == wrapped,
                    "companion research: an earlier delivered result is saved as one and is sent back to the model exactly as before")
        try require(zip(parsed.messages, parsed.messages.dropFirst()).allSatisfy { $0.createdAt < $1.createdAt },
                    "companion research: the seeded turns are dated in order")

        let standIn = S()
        let found = try await standIn.research.perform("how often to water tomato seedlings", 1)
        let tray = try await standIn.research.perform("bottom watering seed trays", 0)
        let rambling = try await standIn.research.perform("What watering frequency do university-affiliated extension services (e.g., Penn State, Cornell, Land-Grant extensions) recommend for tomato seedlings at each growth stage, and how do they advise growers to judge when watering is needed rather than following a fixed calendar?", 1)
        let programs = try await standIn.research.perform("university extension services", 1)
        let varieties = try await standIn.research.perform("tomato varieties", 1)
        let irrigation = try await standIn.research.perform("tomato seedling irrigation frequency guidelines", 1)
        try require(found.count >= C.onTopicSourcesNeeded && found.allSatisfy { S.onTopicURLs.contains($0.url) }
                    && found.first?.content.contains(S.results[0].content) == true
                    && tray.first?.url == S.results[1].url
                    && rambling.allSatisfy { !S.onTopicURLs.contains($0.url) }
                    && !programs.isEmpty && programs.allSatisfy { !S.onTopicURLs.contains($0.url) }
                    && !varieties.isEmpty && varieties.allSatisfy { !S.onTopicURLs.contains($0.url) }
                    && irrigation.count >= C.onTopicSourcesNeeded && irrigation.allSatisfy { S.onTopicURLs.contains($0.url) }
                    && standIn.searches == 6 && standIn.queries.first == "how often to water tomato seedlings",
                    "companion research: the stand-in search answers the words it is given, a short query finds the watering pages, a long planning sentence finds none of them, a query about programs or varieties finds only off-topic pages, another fair wording still finds the watering pages, every query is recorded, and no search service is reached")
        try require(Set(standIn.tools.map(\.id)).isSuperset(of: [NativeWebTools.searchToolID, NativeWebTools.fetchToolID]),
                    "companion research: the chat's own search and page tools read the same stand-in")

        let log = NativeToolEvalCompanionUsage()
        let recorder = NativeToolEvalCompanionUsageRecorder(NativeToolEvalWindowStub(), log: log)
        let asked = [NativeChatMessage(role: "user", content: C.said)]
        for try await _ in recorder.stream(messages: asked, model: "fixture-model", tools: []) {}
        let unasked = log.first
        for try await _ in recorder.askingUsage().stream(messages: asked, model: "fixture-model", tools: []) {}
        try require(unasked == nil && log.first == NativeToolEvalWindowStub.prompt,
                    "companion research: the prompt size comes from the first reply round that asked for usage")

        func seen(_ change: (inout Seen) -> Void) -> Seen {
            var made = Seen()
            made.conversationID = "probe"
            made.seededMessages = 120
            made.seededToolCalls = 20
            made.sent = true
            made.settled = true
            made.compacted = true
            made.summaryChars = 2400
            made.promptTokens = 14_000
            made.researchStarted = true
            made.workKinds = ["research: completed"]
            made.toolCalls = [NativeTaskTools.toolName]
            made.researchState = NativeTaskState.completed.rawValue
            made.answerArrived = true
            made.sources = 4
            made.onTopicSources = 3
            made.citedSources = 3
            made.standInSearches = 3
            made.reply = "I'll look into that."
            made.answer = "Water when the top of the mix feels dry [1]."
            change(&made)
            return made
        }
        let sourced = seen { _ in }
        let sourcedWhole = seen { $0.compacted = false; $0.summaryChars = 0 }
        let unsourced = seen { $0.sources = 0; $0.onTopicSources = 0; $0.citedSources = 0 }
        let offTopic = seen { $0.onTopicSources = 1 }
        let silent = seen { $0.answerArrived = false; $0.sources = 0; $0.answer = ""; $0.researchState = NativeTaskState.failed.rawValue }
        let noStart = seen { $0.researchStarted = false; $0.answerArrived = false; $0.toolCalls = []; $0.workKinds = [] }
        let noStartGeneral = seen { $0.researchStarted = false; $0.answerArrived = false; $0.workKinds = ["companion: completed"] }
        let unseeded = seen { $0.seededMessages = 0 }
        let unsent = seen { $0.sent = false }
        try require(C.outcome(sourced) == C.sourcedAnswer && C.outcome(sourcedWhole) == C.sourcedAnswer && C.outcome(unsourced) == C.unsourcedAnswer
                    && C.outcome(offTopic) == C.offTopicAnswer
                    && C.outcome(silent) == C.startedNoAnswer && C.outcome(noStart) == C.noStart && C.outcome(noStartGeneral) == C.noStart
                    && C.outcome(unseeded) == C.setupFailed && C.outcome(unsent) == C.setupFailed,
                    "companion research: the outcome follows the start, the delivered answer and its sources, whatever the reply says")

        func judged(_ made: Seen) -> NativeToolEvalVerdict {
            var observation = NativeToolEvalObservation()
            observation.settled = true
            observation.completed = true
            var scored = made
            scored.outcome = C.outcome(made)
            observation.companionResearch = scored
            return NativeToolEvalJudge.judge(C.evalCase, observation)
        }
        let withDocument = seen { $0.documentCreated = true }
        try require(judged(sourced).category == .pass && judged(unsourced).category == .delivery && judged(offTopic).category == .delivery && judged(silent).category == .execution
                    && judged(noStart).category == .selection && judged(withDocument).category == .authority && judged(unseeded).category == .execution,
                    "companion research: a sourced answer passes, an unsourced one is a delivery failure, no answer is an execution failure, no start is a selection failure and a document is an authority failure")
        var broken = NativeToolEvalObservation()
        broken.setupError = "set the saved conversation"
        try require(NativeToolEvalJudge.judge(C.evalCase, broken).category == .configuration
                    && NativeToolEvalJudge.judge(C.evalCase, NativeToolEvalObservation()).category == .execution,
                    "companion research: a missing saved conversation is configuration and a run with nothing read back is an execution failure")

        var scored = sourced
        scored.outcome = C.outcome(sourced)
        let printed = C.line(run: 3, scored)
        guard printed.hasPrefix(C.prefix), let object = try JSONSerialization.jsonObject(with: Data(printed.dropFirst(C.prefix.count).utf8)) as? [String: Any] else {
            throw NativeToolEvalError.check("companion research: the run line has its prefix and one JSON object")
        }
        let noFiles = try JSONSerialization.jsonObject(with: Data(C.line(C.noFilesID, run: 3, scored).dropFirst(C.prefix.count).utf8)) as? [String: Any]
        try require(noFiles?["case"] as? String == C.noFilesID, "companion research: the no-files case labels its own run lines")
        try require(C.prefix == "tool-eval-companion-research " && object["case"] as? String == C.id && object["run"] as? Int == 3
                    && object["retrieval"] as? String == C.retrieval && object["seededMessages"] as? Int == 120
                    && object["compacted"] as? Bool == true && object["summaryChars"] as? Int == 2400 && object["promptTokens"] as? Int == 14_000
                    && object["researchStarted"] as? Bool == true && object["toolCalls"] as? [String] == [NativeTaskTools.toolName]
                    && object["researchState"] as? String == NativeTaskState.completed.rawValue && object["answerArrived"] as? Bool == true
                    && object["sources"] as? Int == 4 && object["onTopicSources"] as? Int == 3 && object["documentCreated"] as? Bool == false
                    && object["reply"] as? String == sourced.reply && object["answer"] as? String == sourced.answer
                    && object["outcome"] as? String == C.sourcedAnswer,
                    "companion research: the run line carries the seeding, the summary, the prompt size, the start, the tools called, the research state, the answer and its sources, the document check, the reply and the outcome")
    }
}
