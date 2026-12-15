import Foundation

enum MarkerCompatSelftest {
    struct Failure: Error {
        let check: String
    }

    static func run() throws {
        for prefix in ["vera", "tandem"] {
            let header = "\(prefix)-artifact id=\"note\" title=\"Note\" type=\"markdown\""
            for fence in [":::", "```", "~~~"] {
                let start = "Before\n\(fence)\(header)\nA line"
                let parsed = Artifact.parse(start + "\n" + fence)
                guard parsed.clean == "Before", parsed.artifacts.count == 1,
                      parsed.artifacts.first?.content == "A line", parsed.artifacts.first?.id == "note",
                      Artifact.parse(Artifact.closed(start)).artifacts.first?.content == "A line" else {
                    throw Failure(check: "Document \(prefix) \(fence)")
                }
            }
            let call = "<tool_call>\n<function=\(prefix)-artifact>\n<parameter=title>\nNote\n</parameter>\n<parameter=content>\nA line\n</parameter>\n</function>\n</tool_call>"
            let repaired = NativeStrayCall.removed(call)
            guard repaired.contains(":::tandem-artifact"), Artifact.parse(repaired).artifacts.first?.title == "Note" else {
                throw Failure(check: "Recovered document \(prefix)")
            }
            let question = TandemAsk.mock()
            let saved = question.fencedBlock.replacingOccurrences(of: "tandem:ask", with: "\(prefix):ask")
            let parsed = TandemAsk.parse("Before\n" + saved)
            guard parsed.clean == "Before", parsed.ask == question, question.fencedBlock.hasPrefix("```tandem:ask"),
                  TandemAsk.parse("Before\n```\(prefix):ask\n{").clean == "Before" else {
                throw Failure(check: "Question \(prefix)")
            }
            let blocks = """
            ```\(prefix):chart
            {"type":"bar","series":[{"name":"Boxes","points":[{"x":"Thu","y":3}]}]}
            ```
            ```\(prefix):stats
            {"cards":[{"label":"Boxes","value":"3"}]}
            ```
            """
            let segments = TandemBlocks.segments(blocks)
            guard TandemBlocks.hasBlocks(blocks), segments.count == 2,
                  case .chart(_, let chart) = segments[0], chart.series.first?.points.first?.y == 3,
                  case .stats(_, let cards) = segments[1], cards.first?.value == "3" else {
                throw Failure(check: "Chart and statistics \(prefix)")
            }
            let briefing = PulseMarkers.parse("""
            <!--\(prefix)-image https://example.org/image-->
            <!--\(prefix)-tint #123456-->
            <!--\(prefix)-summary Morning-->
            <!--\(prefix)-source 1|Report|https://example.org-->
            <!--\(prefix)-inline 1|https://example.org/photo|Photo|1-->
            Body
            """)
            guard briefing.image == "https://example.org/image", briefing.tint == "#123456", briefing.summary == "Morning",
                  briefing.sources.first?.title == "Report", briefing.inlineImages.first?.caption == "Photo", briefing.body == "Body" else {
                throw Failure(check: "Briefing \(prefix)")
            }
            let prompt = try PromptDocument.parse("---\n\(prefix)-prompt: 1\nname: Summary\nscope: reusable\n---\nWrite a short summary.")
            guard prompt.exported.hasPrefix("---\ntandem-prompt: 1"), prompt.content == "Write a short summary." else {
                throw Failure(check: "Prompt \(prefix)")
            }
        }
        print("Saved reply and prompt compatibility OK")
    }
}
