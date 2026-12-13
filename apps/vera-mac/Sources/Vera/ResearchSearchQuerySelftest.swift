import Foundation

enum ResearchSearchQuerySelftest {
    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NativeTaskFixture.Failure.assertion("Research search queries: " + message) }
    }

    static func run() throws {
        typealias W = NativeResearchWorker
        let planned = W.parsePlan(#"{"subquestions":[{"question":"How often should tomato seedlings be watered indoors?","query":"tomato seedlings watering frequency"},{"question":"Is bottom watering better for seed trays?","query":"bottom watering seed trays"}]}"#, cap: 4)
        try require(planned?.map(\.query) == ["tomato seedlings watering frequency", "bottom watering seed trays"]
                    && planned?.map(\.question) == ["How often should tomato seedlings be watered indoors?", "Is bottom watering better for seed trays?"],
                    "a plan with a question and a query for each step keeps both")

        let rambling = "What watering frequency and schedules do university-affiliated extension services (e.g., Penn State, Cornell, University of Minnesota, Land-Grant extensions) recommend for tomato seedlings at each growth stage?"
        let older = W.parsePlan(#"{"subquestions":["\#(rambling)","Q"]}"#, cap: 4)
        let shortened = older?.first?.query ?? ""
        try require(older?.count == 2 && older?.first?.question == rambling && older?.last?.query == "Q"
                    && shortened.split(separator: " ").count <= NativeResourcePolicy.searchQueryWords
                    && shortened.count <= NativeResourcePolicy.searchQueryCharacters
                    && !shortened.contains("Penn") && !shortened.contains("(") && shortened.hasPrefix("watering frequency"),
                    "a plan of plain sub-questions still parses, and each search is a few words made from its question, never the sentence: \(shortened)")

        let missing = W.parsePlan(#"{"subquestions":[{"question":"Why do seedlings damp off?"},{"question":"Which pots drain best?","query":""}]}"#, cap: 4)
        let wordy = W.parsePlan(#"{"subquestions":[{"question":"Which pots drain best?","query":"\#(rambling)"}]}"#, cap: 4)
        try require(missing?.map(\.query) == ["seedlings damp off", "pots drain best"]
                    && (wordy?.first?.query.split(separator: " ").count ?? 99) <= NativeResourcePolicy.searchQueryWords,
                    "a missing, empty or long query falls back to a short one, so the step never fails over it")

        let thinking = W.parsePlan("<think>The {plan} needs care.</think>\n{\"subquestions\":[{\"question\":\"What is Luma?\",\"query\":\"Luma moon\"}]}", cap: 4)
        try require(thinking?.first?.query == "Luma moon" && W.parsePlan("no plan here", cap: 4) == nil
                    && W.parsePlan(#"{"subquestions":[]}"#, cap: 4) == nil
                    && W.parsePlan(#"{"subquestions":["a","b","c","d","e"]}"#, cap: 3)?.count == 3,
                    "thinking before the plan is skipped, an unreadable or empty plan is refused, and the cap holds")

        try require(W.shortQuery("What is Luma?") == "Luma" && W.shortQuery("") == ""
                    && W.searchQuery("  plain words  ", from: "ignored") == "plain words",
                    "a short query drops filler words and a short offered query is used as given")

        try require(W.planPrompt(identity: NativeWorkerIdentity(assistantName: "Nova", ownerName: "Jordan")).contains("\"query\""),
                    "the planner is asked for a search query with each sub-question")
    }
}
