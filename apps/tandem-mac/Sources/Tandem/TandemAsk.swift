import Foundation

struct TandemAskOption: Hashable, Codable {
    let label: String
    var description: String = ""
}

struct TandemAsk: Hashable, Codable {
    let question: String
    var multiSelect: Bool = false
    let options: [TandemAskOption]

    static func parse(_ text: String) -> (clean: String, ask: TandemAsk?) {
        let ns = text as NSString
        if let re = try? NSRegularExpression(pattern: "```\(ReplyMarker.prefixPattern):ask\\s*\\n([\\s\\S]*?)```", options: []),
           let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) {
            let json = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            if let data = json.data(using: .utf8),
               let ask = try? JSONDecoder().decode(TandemAsk.self, from: data),
               !ask.options.isEmpty {
                let clean = (ns.replacingCharacters(in: m.range, with: ""))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return (clean, ask)
            }
        }
        // Incomplete trailing block while streaming — hide it, no question yet.
        if let re = try? NSRegularExpression(pattern: "```\(ReplyMarker.prefixPattern):ask[\\s\\S]*$", options: []),
           let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) {
            let clean = (ns.replacingCharacters(in: m.range, with: ""))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (clean, nil)
        }
        return (text, nil)
    }

    var fencedBlock: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        func quoted(_ value: String) -> String {
            (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
        }
        let options = options.map { "{\"label\":" + quoted($0.label) + ",\"description\":" + quoted($0.description) + "}" }
        let json = "{\"question\":" + quoted(question) + ",\"multiSelect\":" + (multiSelect ? "true" : "false")
            + ",\"options\":[" + options.joined(separator: ",") + "]}"
        return "```tandem:ask\n" + json + "\n```"
    }

    static func modelText(_ text: String, ask: TandemAsk?) -> String {
        guard let ask else { return text }
        return text.isEmpty ? ask.fencedBlock : text + "\n\n" + ask.fencedBlock
    }

    static func mock() -> TandemAsk {
        TandemAsk(
            question: "Which Spanish white should we plan next?",
            multiSelect: false,
            options: [
                .init(label: "Albariño", description: "Crisp, saline, coastal (Rías Baixas style)."),
                .init(label: "Verdejo", description: "Aromatic, herbal, a touch of bitterness (Rueda)."),
                .init(label: "Godello", description: "Textured, stone fruit, a step up in body (Valdeorras)."),
            ]
        )
    }
}
