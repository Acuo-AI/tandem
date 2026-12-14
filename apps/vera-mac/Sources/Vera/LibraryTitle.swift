import Foundation

enum LibraryTitle {
    static let oldImageName = #"^[\p{Ll}\p{Lo}\p{N}]+(-[\p{Ll}\p{Lo}\p{N}]+){0,5}-[0-9]{2,5}x[0-9]{2,5}$"#

    static func shown(_ title: String, kind: ArtifactKind) -> String {
        guard kind == .image, title.range(of: oldImageName, options: .regularExpression) != nil,
              let cut = title.range(of: #"-[0-9]{2,5}x[0-9]{2,5}$"#, options: .regularExpression) else { return title }
        return capitalized(title[..<cut.lowerBound].replacingOccurrences(of: "-", with: " "))
    }

    static func fromPrompt(_ prompt: String) -> String {
        let words = prompt.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).prefix(6)
        return capitalized(words.joined(separator: " "))
    }

    static func capitalized(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }

    static func matches(_ record: ArtifactRecord, query: String) -> Bool {
        record.title.localizedCaseInsensitiveContains(query) || record.shownTitle.localizedCaseInsensitiveContains(query)
    }
}

extension ArtifactRecord {
    var shownTitle: String { LibraryTitle.shown(title, kind: kind) }
}
