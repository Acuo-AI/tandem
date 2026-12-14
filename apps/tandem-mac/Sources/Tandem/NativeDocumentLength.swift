import Foundation

enum NativeDocumentLength {
    static let counts: [String: Double] = [
        "half a": 0.5, "half": 0.5, "single": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5,
        "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
    ]

    static let units: [String: Int] = [
        "a": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
        "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18,
        "nineteen": 19, "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90,
    ]

    private static let spelledWords = "a|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety|hundred|thousand|and"
    private static let edge = #"(?<![\p{L}\p{N}.,])"#
    private static let end = #"(?![\p{L}\p{N}])"#
    private static let pagePattern = #"(?i)"# + edge + #"(half\s+a|half|single|one|two|three|four|five|six|seven|eight|nine|ten|\d{1,2}(?:\.\d{1,2})?)(?:\s*-\s*|\s+)pages?(?:\s*-?\s*long)?"# + end
    private static let qualifier = #"(?:(?:about|around|roughly|approximately|under|at\s+most|no\s+more\s+than|up\s+to|less\s+than|fewer\s+than)\s+)?"#
    private static let wordPattern = #"(?i)"# + edge + qualifier + #"(\d{1,3}(?:,\d{3})+|\d{2,5}|(?:(?:"# + spelledWords + #")(?:\s+|\s*-\s*))*(?:hundred|thousand|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|nineteen|twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety))(?:\s*-\s*|\s+)words?(?:\s*-?\s*long)?"# + end
    private static let describesMaterial = #"(?i)(?:\b(?:the|these|those|this|that|my|your|his|her|our|their|its|attached|existing)\s+(?:\S+\s+)?|\b(?:based\s+on|from|summari[sz]e|summari[sz]ing|read|reading)\s+(?:(?:a|an|the|this|that|my|your|our|their)\s+)?)$"#
    private static let ofMaterial = #"(?i)^\s+of\b"#

    static func stated(in text: String) -> String? {
        let found = [pagePattern, wordPattern].flatMap { all($0, in: text) }.sorted { $0.lowerBound < $1.lowerBound }
        for range in found {
            let before = String(text[text.startIndex..<range.lowerBound])
            let after = String(text[range.upperBound...])
            if matches(describesMaterial, in: before) || matches(ofMaterial, in: after) { continue }
            let phrase = String(text[range]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !phrase.isEmpty, phrase.count <= NativeResourcePolicy.headingCharacters, readable(phrase) else { continue }
            return phrase
        }
        return nil
    }

    static func pages(_ length: String) -> Double? {
        guard let match = groups(pagePattern, in: length), let raw = match.first else { return nil }
        let key = raw.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if let value = counts[key] { return value }
        guard let value = Double(key), value > 0 else { return nil }
        return value
    }

    static func words(_ length: String) -> Int? {
        guard let match = groups(wordPattern, in: length), let raw = match.first else { return nil }
        if let value = Int(raw.replacingOccurrences(of: ",", with: "")) { return value > 0 ? value : nil }
        return spelled(raw)
    }

    static func spelled(_ text: String) -> Int? {
        let tokens = text.lowercased().split { $0.isWhitespace || $0 == "-" }.map(String.init).filter { $0 != "and" }
        guard !tokens.isEmpty else { return nil }
        var total = 0
        var current = 0
        for token in tokens {
            if let value = units[token] { current += value }
            else if token == "hundred" { current = max(current, 1) * 100 }
            else if token == "thousand" { total += max(current, 1) * 1000; current = 0 }
            else { return nil }
        }
        let value = total + current
        return value >= 10 ? value : nil
    }

    static func readable(_ length: String) -> Bool {
        words(length) != nil || pages(length) != nil
    }

    static func over(_ length: String, pages: Int?, words: Int) -> Bool? {
        if let asked = Self.words(length) { return words > asked }
        guard let asked = Self.pages(length), let pages else { return nil }
        return Double(pages) > asked.rounded(.up)
    }

    private static func all(_ pattern: String, in text: String) -> [Range<String.Index>] {
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
        return expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text) }
    }

    private static func matches(_ pattern: String, in text: String) -> Bool {
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return false }
        return expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func groups(_ pattern: String, in text: String) -> [String]? {
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<match.numberOfRanges).compactMap { Range(match.range(at: $0), in: text).map { String(text[$0]) } }
    }
}
