import AppKit
import ImageIO
import SwiftUI

@MainActor
final class LibraryPreviewCache {
    static let shared = LibraryPreviewCache()

    static let pictureCount = 240
    static let pictureBytes = 128 * 1024 * 1024
    static var decodesInline = false

    private var latest: [String: ArtifactVersion?] = [:]
    private var titles: [String: String] = [:]
    private let pictures: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = pictureCount
        cache.totalCostLimit = pictureBytes
        return cache
    }()
    private var unreadable: Set<String> = []
    private var excerpts: [String: String?] = [:]

    func title(_ record: ArtifactRecord, store: ChatStore) -> String {
        let key = "\(record.id)|\(record.title)|\(record.updatedAt.timeIntervalSince1970)|\(record.versionCount)"
        if let cached = titles[key] { return cached }
        let made = LibraryTitle.shown(record.title, kind: record.kind, prompt: version(record, store: store)?.details.prompt)
        if titles.count >= Self.pictureCount * 4 { titles.removeAll() }
        titles[key] = made
        return made
    }

    func version(_ record: ArtifactRecord, store: ChatStore) -> ArtifactVersion? {
        let key = "\(record.id)|\(record.updatedAt.timeIntervalSince1970)|\(record.versionCount)"
        if let cached = latest[key] { return cached }
        let found = store.artifactVersions(record.id).last
        latest[key] = found
        return found
    }

    func cachedThumbnail(_ version: ArtifactVersion, store: ChatStore) -> LibraryThumbnailState? {
        guard store.artifactFileURL(version) != nil else {
            pictures.removeObject(forKey: version.id as NSString)
            return .unreadable
        }
        if let hit = pictures.object(forKey: version.id as NSString) { return .shown(hit) }
        return unreadable.contains(version.id) ? .unreadable : nil
    }

    func thumbnail(_ version: ArtifactVersion, store: ChatStore) async -> LibraryThumbnailState {
        if let known = cachedThumbnail(version, store: store) { return known }
        guard let url = store.artifactFileURL(version) else { return .unreadable }
        let decoded: LibraryDecodedPicture?
        if Self.decodesInline {
            decoded = LibraryThumbnailDecoder.decode(url)
        } else {
            decoded = await LibraryThumbnailDecoder.shared.image(url)
        }
        if Task.isCancelled { return .waiting }
        return remember(decoded, for: version)
    }

    func inlineThumbnail(_ version: ArtifactVersion, store: ChatStore) -> LibraryThumbnailState {
        if let known = cachedThumbnail(version, store: store) { return known }
        return remember(store.artifactFileURL(version).flatMap(LibraryThumbnailDecoder.decode), for: version)
    }

    private func remember(_ decoded: LibraryDecodedPicture?, for version: ArtifactVersion) -> LibraryThumbnailState {
        guard let decoded else {
            if unreadable.count >= Self.pictureCount { unreadable.removeAll() }
            unreadable.insert(version.id)
            return .unreadable
        }
        let picture = NSImage(cgImage: decoded.image, size: NSSize(width: decoded.image.width, height: decoded.image.height))
        pictures.setObject(picture, forKey: version.id as NSString, cost: decoded.image.width * decoded.image.height * 4)
        return .shown(picture)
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

enum LibraryThumbnailState {
    case waiting
    case shown(NSImage)
    case unreadable
}

final class LibraryDecodedPicture: @unchecked Sendable {
    let image: CGImage

    init(_ image: CGImage) { self.image = image }
}

actor LibraryThumbnailDecoder {
    static let shared = LibraryThumbnailDecoder()
    static let pixels = 720

    func image(_ url: URL) -> LibraryDecodedPicture? {
        guard !Task.isCancelled else { return nil }
        return Self.decode(url)
    }

    nonisolated static func decode(_ url: URL) -> LibraryDecodedPicture? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map(LibraryDecodedPicture.init)
    }
}

struct LibraryThumbnail<Fallback: View>: View {
    @EnvironmentObject var store: ChatStore
    let version: ArtifactVersion
    @ViewBuilder let fallback: () -> Fallback
    @State private var loaded: (id: String, state: LibraryThumbnailState)?

    private var state: LibraryThumbnailState {
        if LibraryPreviewCache.decodesInline { return LibraryPreviewCache.shared.inlineThumbnail(version, store: store) }
        if let known = LibraryPreviewCache.shared.cachedThumbnail(version, store: store) { return known }
        if let loaded, loaded.id == version.id { return loaded.state }
        return .waiting
    }

    var body: some View {
        Group {
            switch state {
            case .shown(let picture): Image(nsImage: picture).resizable().aspectRatio(contentMode: .fill)
            case .unreadable: fallback()
            case .waiting: Color.clear
            }
        }
        .task(id: version.id) {
            let id = version.id
            let found = await LibraryPreviewCache.shared.thumbnail(version, store: store)
            guard !Task.isCancelled, id == version.id, !Self.waiting(found) else { return }
            loaded = (id, found)
        }
    }

    static func waiting(_ state: LibraryThumbnailState) -> Bool {
        if case .waiting = state { return true }
        return false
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
                if let version {
                    LibraryThumbnail(version: version) { mark }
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
            Text(store.libraryTitle(record)).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textPrimary)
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
