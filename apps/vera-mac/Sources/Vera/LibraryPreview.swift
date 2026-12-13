import AppKit
import ImageIO
import SwiftUI

@MainActor
final class LibraryPreviewCache {
    static let shared = LibraryPreviewCache()

    private var latest: [String: ArtifactVersion?] = [:]
    private var thumbnails: [String: NSImage?] = [:]
    private var excerpts: [String: String?] = [:]

    func version(_ record: ArtifactRecord, store: ChatStore) -> ArtifactVersion? {
        let key = "\(record.id)|\(record.updatedAt.timeIntervalSince1970)|\(record.versionCount)"
        if let cached = latest[key] { return cached }
        let found = store.artifactVersions(record.id).last
        latest[key] = found
        return found
    }

    func thumbnail(_ version: ArtifactVersion, store: ChatStore) -> NSImage? {
        if let cached = thumbnails[version.id] { return cached }
        var made: NSImage?
        if let url = store.artifactFileURL(version), let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 720,
                kCGImageSourceCreateThumbnailWithTransform: true,
            ]
            if let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                made = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
            }
        }
        thumbnails[version.id] = made
        return made
    }

    func excerpt(_ version: ArtifactVersion, title: String, store: ChatStore) -> String? {
        if let cached = excerpts[version.id] { return cached }
        let made = store.artifactText(version).map { LibraryExcerpt.plain($0, title: title) }
        excerpts[version.id] = made
        return made
    }
}

enum LibraryExcerpt {
    static let limit = 700

    static func plain(_ text: String, title: String) -> String {
        var lines: [String] = []
        var fenced = false
        var count = 0
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") { fenced.toggle(); continue }
            if !fenced, rule(line) { continue }
            var shown = fenced ? raw : stripped(line)
            if lines.isEmpty, !fenced, shown.isEmpty { continue }
            if lines.isEmpty, shown.caseInsensitiveCompare(title) == .orderedSame { continue }
            if shown.isEmpty, lines.last?.isEmpty ?? true { continue }
            if count + shown.count > limit { shown = String(shown.prefix(max(0, limit - count))) }
            lines.append(shown)
            count += shown.count + 1
            if count >= limit { break }
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func rule(_ line: String) -> Bool {
        line.range(of: #"^\|?\s*:?-{3,}:?\s*(\|\s*:?-{3,}:?\s*)*\|?$"#, options: .regularExpression) != nil
            || line.range(of: #"^([-*_]\s*){3,}$"#, options: .regularExpression) != nil
    }

    static func stripped(_ line: String) -> String {
        if line.hasPrefix("|") {
            let cells = line.split(separator: "|", omittingEmptySubsequences: false)
                .map { stripped(String($0).trimmingCharacters(in: .whitespaces)) }
                .filter { !$0.isEmpty }
            return cells.joined(separator: " · ")
        }
        var value = line
        while value.hasPrefix("#") { value.removeFirst() }
        if value.hasPrefix("> ") { value.removeFirst(2) }
        if value.hasPrefix("- ") || value.hasPrefix("* ") || value.hasPrefix("+ ") { value = "• " + value.dropFirst(2) }
        if value.hasPrefix("• [ ] ") || value.hasPrefix("• [x] ") || value.hasPrefix("• [X] ") { value = "• " + value.dropFirst(6) }
        value = value.replacingOccurrences(of: #"!\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        value = value.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        value = value.replacingOccurrences(of: #"[ \t]*\[\d+(,\s*\d+)*\]"#, with: "", options: .regularExpression)
        for mark in ["**", "__", "~~", "`"] { value = value.replacingOccurrences(of: mark, with: "") }
        return value.trimmingCharacters(in: .whitespaces)
    }
}

struct LibraryPreview: View {
    @EnvironmentObject var store: ChatStore
    let record: ArtifactRecord

    var body: some View {
        let cache = LibraryPreviewCache.shared
        let version = cache.version(record, store: store)
        ZStack(alignment: .top) {
            Theme.sidebar
            switch record.kind {
            case .image:
                if let version, let picture = cache.thumbnail(version, store: store) {
                    Image(nsImage: picture).resizable().aspectRatio(contentMode: .fill)
                } else {
                    mark
                }
            case .fileChange:
                page { fileChange(version) }
            case .document, .canvas:
                if let version, let text = cache.excerpt(version, title: record.title, store: store) {
                    page { writing(text, mono: record.kind == .canvas && !Self.reads(version)) }
                } else {
                    mark
                }
            }
        }
        .clipped()
        .accessibilityHidden(true)
    }

    static func reads(_ version: ArtifactVersion) -> Bool {
        (version.details.canvasType ?? .markdown) == .markdown
    }

    private var mark: some View {
        InterfaceIconView(icon: record.kind.icon, size: InterfaceIconSize.placeholder)
            .foregroundStyle(Theme.textSecondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func page<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            content()
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.top, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.surface)
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 6, topTrailingRadius: 6))
        .overlay(UnevenRoundedRectangle(topLeadingRadius: 6, topTrailingRadius: 6).stroke(Theme.hairline, lineWidth: 1))
        .padding(.horizontal, 24).padding(.top, 22)
        .padding(.bottom, -8)
    }

    private func writing(_ text: String, mono: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(record.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textPrimary)
                .lineLimit(2)
            Text(text)
                .font(mono ? .system(size: 7.5, design: .monospaced) : .system(size: 8))
                .foregroundStyle(Theme.textSecondary)
                .lineSpacing(1.5)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func fileChange(_ version: ArtifactVersion?) -> some View {
        let details = version?.details ?? ArtifactDetails()
        let change = NativeFileChange(path: details.filePath ?? record.title, kind: details.changeKind ?? .edited,
                                      movedFrom: details.movedFrom)
        return VStack(alignment: .leading, spacing: 6) {
            InterfaceIconView(icon: record.kind.icon, size: InterfaceIconSize.row).foregroundStyle(Theme.textSecondary)
            Text(change.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textPrimary).lineLimit(2)
            if let path = details.filePath {
                Text(path).font(.system(size: 8, design: .monospaced)).foregroundStyle(Theme.textSecondary).lineLimit(2)
            }
        }
    }
}
