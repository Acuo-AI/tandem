import Foundation

enum ReplyMarker {
    static let prefixPattern = "(?:tandem|vera)"
    static let artifactNames = ["tandem-artifact", "vera-artifact"]
}

enum ArtifactType: String, Codable { case markdown, code, html, svg, mermaid, unknown }

struct Artifact: Identifiable, Hashable, Codable {
    var id: String
    var title: String
    var type: ArtifactType
    var language: String      // for code artifacts (e.g. "swift")
    var content: String
    var updatedAt: Date = Date()

    static func parse(_ given: String) -> (clean: String, artifacts: [Artifact]) {
        let text = opened(given)
        let ns = text as NSString
        var artifacts: [Artifact] = []
        guard let re = try? NSRegularExpression(
            pattern: "(?m)^:::\(ReplyMarker.prefixPattern)-artifact([^\\n]*)\\n([\\s\\S]*?)\\n:::\\s*$", options: []) else {
            return (text, [])
        }
        let matches = re.matches(in: text, range: NSRange(location: 0, length: ns.length))
        for m in matches {
            let attrs = ns.substring(with: m.range(at: 1))
            let body = ns.substring(with: m.range(at: 2))
            artifacts.append(make(attrs: attrs, body: body))
        }
        var clean = re.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: "")
        // Hide an incomplete trailing block while streaming.
        if let openRe = try? NSRegularExpression(pattern: "(?m)^:::\(ReplyMarker.prefixPattern)-artifact[\\s\\S]*$", options: []) {
            let cns = clean as NSString
            if let mm = openRe.firstMatch(in: clean, range: NSRange(location: 0, length: cns.length)) {
                clean = cns.replacingCharacters(in: mm.range, with: "")
            }
        }
        return (clean.trimmingCharacters(in: .whitespacesAndNewlines), artifacts)
    }

    var shownLanguage: String? {
        let name = language.trimmingCharacters(in: .whitespaces)
        return type == .code && !name.isEmpty ? name : nil
    }

    static func opened(_ text: String) -> String {
        guard ReplyMarker.artifactNames.contains(where: text.contains) else { return text }
        var lines = text.components(separatedBy: "\n")
        var opening: (line: Int, mark: Character, count: Int)?
        var inner: (mark: Character, count: Int)?
        var inDirective = false
        for index in lines.indices {
            let line = lines[index].trimmingCharacters(in: .whitespaces)
            if inDirective {
                if lines[index].hasPrefix(":::"), line == ":::" { inDirective = false }
                continue
            }
            if inner == nil, ReplyMarker.artifactNames.contains(where: { lines[index].hasPrefix(":::" + $0) }) {
                inner = opening.map { ($0.mark, $0.count) }
                opening = nil
                inDirective = true
                continue
            }
            let mark = line.first
            let count = mark == "`" || mark == "~" ? line.prefix { $0 == mark }.count : 0
            let rest = line.dropFirst(count).trimmingCharacters(in: .whitespaces)
            let named = ReplyMarker.artifactNames.contains { rest == $0 || rest.hasPrefix($0 + " ") }
            guard count >= 3, let mark, mark != "`" || named || !rest.contains("`") else { continue }
            if let fence = inner {
                if mark == fence.mark, count >= fence.count, rest.isEmpty { inner = nil }
            } else if let document = opening {
                if !rest.isEmpty {
                    inner = (mark, count)
                } else if mark == document.mark, count >= document.count {
                    opening = nil
                    guard index > document.line + 1 else { continue }
                    for body in (document.line + 1)..<index where lines[body].hasPrefix(":::") && lines[body].trimmingCharacters(in: .whitespaces) == ":::" {
                        lines[body] = " " + lines[body]
                    }
                    let head = lines[document.line].trimmingCharacters(in: .whitespaces).dropFirst(document.count)
                    lines[document.line] = ":::" + head.trimmingCharacters(in: .whitespaces)
                    lines[index] = ":::"
                }
            } else if named {
                opening = (index, mark, count)
            } else {
                inner = (mark, count)
            }
        }
        return lines.joined(separator: "\n")
    }

    static func arriving(_ text: String) -> String {
        guard let end = text.lastIndex(of: "\n"), ReplyMarker.artifactNames.contains(where: text.contains) else { return text }
        let before = String(text[..<end])
        let last = text[end...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard let mark = last.first, mark == "`" || mark == "~", last.allSatisfy({ $0 == mark }),
              parse(before).artifacts.count < parse(text).artifacts.count else { return text }
        return before
    }

    static func closed(_ text: String) -> String {
        guard ReplyMarker.artifactNames.contains(where: text.contains) else { return text }
        let count = parse(text).artifacts.count
        let ended = String(text.reversed().drop(while: \.isNewline).reversed())
        func opens(_ closed: String) -> Bool {
            let found = parse(closed).artifacts
            return found.count > count && found.last?.content.allSatisfy(\.isWhitespace) == false
        }
        let fence = text.range(of: "(?m)^[ \\t]*(`{3,}|~{3,})(?=[ \\t]*\(ReplyMarker.prefixPattern)-artifact)", options: [.regularExpression, .backwards])
            .map { text[$0].trimmingCharacters(in: .whitespaces) }
        return [":::", fence].compactMap { $0 }.map { ended + "\n" + $0 }.first(where: opens) ?? text
    }

    static func make(attrs: String, body: String) -> Artifact {
        let a = parseAttrs(attrs)
        let lang = a["language"] ?? a["lang"] ?? ""
        let type: ArtifactType = {
            switch (a["type"] ?? "").lowercased() {
            case "markdown", "md": return .markdown
            case "html": return .html
            case "svg": return .svg
            case "mermaid": return .mermaid
            case "code": return ["markdown", "md"].contains(lang.lowercased()) ? .markdown : .code
            default:
                if ["markdown", "md"].contains(lang.lowercased()) { return .markdown }
                if lang.lowercased() == "html" { return .html }
                if lang.lowercased() == "svg" { return .svg }
                if lang.lowercased() == "mermaid" { return .mermaid }
                return lang.isEmpty ? .markdown : .code
            }
        }()
        let title = a["title"] ?? "Untitled"
        let id = a["id"] ?? title.lowercased().replacingOccurrences(of: " ", with: "-")
        return Artifact(id: id, title: title, type: type, language: lang, content: body)
    }

    /// Parse `key="value"` / `key=value` pairs from the directive header.
    private static func parseAttrs(_ s: String) -> [String: String] {
        var out: [String: String] = [:]
        guard let re = try? NSRegularExpression(pattern: "(\\w+)\\s*=\\s*\"([^\"]*)\"|(\\w+)\\s*=\\s*(\\S+)") else { return out }
        let ns = s as NSString
        for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            if m.range(at: 1).location != NSNotFound {
                out[ns.substring(with: m.range(at: 1))] = ns.substring(with: m.range(at: 2))
            } else if m.range(at: 3).location != NSNotFound {
                out[ns.substring(with: m.range(at: 3))] = ns.substring(with: m.range(at: 4))
            }
        }
        return out
    }

    static func mock() -> Artifact {
        Artifact(id: "demo-svg", title: "Logo mark sketch", type: .svg, language: "",
                 content: "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"120\" height=\"120\"><circle cx=\"60\" cy=\"60\" r=\"50\" fill=\"#E8923B\"/></svg>")
    }
}
