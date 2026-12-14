import Foundation

enum LibraryTitle {
    static let sizeSuffix = #"-[0-9]{2,5}x[0-9]{2,5}$"#

    static func words(_ prompt: String) -> [Substring] {
        Array(prompt.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).prefix(6))
    }

    static func oldSlug(_ prompt: String) -> String {
        let slug = words(prompt).map { $0.lowercased() }.joined(separator: "-")
        return slug.isEmpty ? "image" : slug
    }

    static func shown(_ title: String, kind: ArtifactKind, prompt: String?) -> String {
        guard kind == .image, let prompt, let cut = title.range(of: sizeSuffix, options: .regularExpression),
              title[..<cut.lowerBound] == oldSlug(prompt) else { return title }
        let readable = fromPrompt(prompt)
        return readable.isEmpty ? "Image" : readable
    }

    static func fromPrompt(_ prompt: String) -> String {
        capitalized(words(prompt).joined(separator: " "))
    }

    static func capitalized(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }

    static func matches(_ record: ArtifactRecord, shown: String, query: String) -> Bool {
        record.title.localizedCaseInsensitiveContains(query) || shown.localizedCaseInsensitiveContains(query)
    }
}

extension ChatStore {
    func libraryTitle(_ record: ArtifactRecord) -> String {
        guard record.kind == .image else { return record.title }
        return LibraryTitle.shown(record.title, kind: record.kind, prompt: LibraryPreviewCache.shared.version(record, store: self)?.details.prompt)
    }
}
