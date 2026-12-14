import AppKit
import Foundation
import SwiftUI

@MainActor
enum LibraryTitleSelftest {
    static func run() async throws {
        let require = NativeTaskFixture.require
        try titles(require)
        try names(require)
        try search(require)
        try await pictures(require)
        print("  library titles OK")
    }

    static func record(_ title: String, kind: ArtifactKind = .image) -> ArtifactRecord {
        ArtifactRecord(id: UUID().uuidString, kind: kind, title: title, conversationID: nil, originTitle: nil,
                       createdAt: Date(), updatedAt: Date(), versionCount: 1)
    }

    static func titles(_ require: (Bool, String) throws -> Void) throws {
        let nook = "A tiny, moss-green reading nook at dusk with lamps"
        let cases: [(String, ArtifactKind, String?, String)] = [
            ("a-tiny-moss-green-reading-nook-1024x1024", .image, nook, "A tiny moss green reading nook"),
            ("a-tiny-moss-green-reading-nook-1536x1024", .image, nook, "A tiny moss green reading nook"),
            ("image-1024x1024", .image, "!!!", "Image"),
            ("3-red-doors-1536x1024", .image, "3 red doors", "3 red doors"),
            ("jardín-de-menta-1024x1024", .image, "Jardín de menta", "Jardín de menta"),
            ("庭-1024x1024", .image, "庭", "庭"),
            ("a-tiny-moss-green-reading-nook-1024x1024", .document, nook, "a-tiny-moss-green-reading-nook-1024x1024"),
            ("a-tiny-moss-green-reading-nook-1024x1024", .image, nil, "a-tiny-moss-green-reading-nook-1024x1024"),
            ("x-ray-1024x1024", .image, "a chest x-ray in soft light", "x-ray-1024x1024"),
            ("room-12x18", .image, "a bright room", "room-12x18"),
            ("a-tiny-moss-green-reading-nook", .image, nook, "a-tiny-moss-green-reading-nook"),
            ("Moss-green reading nook", .image, nook, "Moss-green reading nook"),
            ("Q3-plan", .image, "a quarterly plan", "Q3-plan"),
            ("Pasted image", .image, nil, "Pasted image"),
            ("", .image, nook, ""),
        ]
        for (stored, kind, prompt, expected) in cases {
            let shown = LibraryTitle.shown(stored, kind: kind, prompt: prompt)
            try require(shown == expected, "\(stored) as \(kind) shows as \(expected), not \(shown)")
        }
    }

    static func names(_ require: (Bool, String) throws -> Void) throws {
        try require(LibraryTitle.fromPrompt("a tiny, moss-green reading nook at dusk with lamps") == "A tiny moss green reading nook",
                    "The fallback is the prompt's first six words in plain spacing")
        try require(NativeImageTools.preferredName(prompt: "a red door", title: nil) == "A red door.png", "With no title, the image is named from its prompt")
        try require(NativeImageTools.preferredName(prompt: "a red door", title: "  Moss-green\n reading nook ") == "Moss-green reading nook.png",
                    "A given title names the image, on one line, with its own hyphens kept")
        try require(NativeImageTools.preferredName(prompt: "!!!", title: nil) == "Image.png", "A prompt with no words still gives a name")
        let long = NativeImageTools.preferredName(prompt: "x", title: String(repeating: "word ", count: 60))
        try require(long.count <= NativeImageTools.titleLimit + 4, "A long title is held to the limit")
        try require(!NativeImageTools.preferredName(prompt: "a red door", title: nil).contains("1024"), "New names carry no size")
    }

    static func search(_ require: (Bool, String) throws -> Void) throws {
        let old = record("a-tiny-moss-green-reading-nook-1024x1024")
        let shown = LibraryTitle.shown(old.title, kind: .image, prompt: "A tiny, moss-green reading nook at dusk")
        try require(old.title == "a-tiny-moss-green-reading-nook-1024x1024", "Showing a readable title leaves the stored title as it was")
        try require(LibraryTitle.matches(old, shown: shown, query: "green reading"), "The readable title finds the image")
        try require(LibraryTitle.matches(old, shown: shown, query: "moss-green"), "The stored title still finds the image")
        try require(!LibraryTitle.matches(old, shown: shown, query: "greenhouse"), "Other words don't")
        let plan = record("Spring garden plan", kind: .document)
        let titles = [old.id: shown, plan.id: plan.title]
        let found = ArtifactLibrarySelection(search: "green reading").visible([old, plan], title: { titles[$0.id] ?? $0.title })
        try require(found.map(\.id) == [old.id], "Library search finds the image once by its readable title")
        let zinnia = record("a-zinnia-bed-1024x1024")
        let mint = record("Mint guide", kind: .document)
        let named = [zinnia.id: "Zinnia bed", mint.id: mint.title]
        try require(LibrarySort.name.sorted([zinnia, mint]).map(\.id) == [zinnia.id, mint.id], "By stored title the image would come first")
        let sorted = LibrarySort.name.sorted([zinnia, mint], title: { named[$0.id] ?? $0.title })
        try require(sorted.map(\.id) == [mint.id, zinnia.id], "Sort by name uses the readable title, so Mint guide comes before Zinnia bed")
    }

    static func png(width: Int, height: Int) -> Data? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    static func pictures(_ require: (Bool, String) throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("library-titles-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let wide = folder.appendingPathComponent("wide.png")
        let tall = folder.appendingPathComponent("tall.png")
        let broken = folder.appendingPathComponent("broken.png")
        guard let wideData = png(width: 2048, height: 1024), let tallData = png(width: 300, height: 900) else {
            throw NativeTaskFixture.Failure.assertion("The test pictures are made")
        }
        try wideData.write(to: wide)
        try tallData.write(to: tall)
        try Data("not a picture".utf8).write(to: broken)

        let first = await LibraryThumbnailDecoder.shared.image(wide)
        try require(first?.image.width == LibraryThumbnailDecoder.pixels && first?.image.height == LibraryThumbnailDecoder.pixels / 2,
                    "A large picture is scaled down off the main thread and keeps its shape")
        let second = await LibraryThumbnailDecoder.shared.image(tall)
        try require(second?.image.width == 240 && second?.image.height == LibraryThumbnailDecoder.pixels, "A tall portrait picture is held to the limit and keeps its shape")
        try require(await LibraryThumbnailDecoder.shared.image(broken) == nil, "A file that isn't a picture gives no preview, so the card shows its mark")
        try require(LibraryPreviewCache.pictureCount > 0 && LibraryPreviewCache.pictureBytes > 0, "The preview cache has a bound")
        try require(LibraryThumbnail<EmptyView>.waiting(.waiting) && !LibraryThumbnail<EmptyView>.waiting(.unreadable),
                    "A preview still loading is told apart from one that can't be read")
    }
}
