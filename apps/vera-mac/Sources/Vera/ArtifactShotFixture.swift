import AppKit
import Foundation
import SwiftUI

@MainActor
enum ArtifactShotFixture {
    struct Seeded {
        let store: ChatStore
        let selection: String?
        var filter: ArtifactKindFilter = .all
        var search = ""
        var notice: ArtifactExportNotice? = nil
        var sort: LibrarySort = .lastOpened
        var layout: LibraryLayout? = nil
    }

    static func spread(_ repository: LocalChatRepository, now: Date = Date()) {
        let hour: Double = 3600
        let ages: [(String, made: Double, changed: Double, opened: Double?)] = [
            ("Greenhouse heating options", 50 * hour, 23 * hour, 2 * hour),
            ("Planting calendar", 9 * 24 * hour, 9 * 24 * hour, 26 * hour),
            ("a-small-glass-greenhouse-at-dusk-1024x640", 3 * 24 * hour, 3 * 24 * hour, nil),
            ("beds.md", 5 * 24 * hour, 5 * 24 * hour, nil),
            ("old-seed-list.txt", 12 * 24 * hour, 12 * 24 * hour, nil),
            ("Heater controller notes", 30 * 24 * hour, 4 * 24 * hour, nil),
            ("Cold frame timing", 40 * 24 * hour, 40 * 24 * hour, 20 * 24 * hour),
            ("Seed order", 60 * 24 * hour, 60 * 24 * hour, nil),
        ]
        try? repository.database.write { db in
            for (title, made, changed, opened) in ages {
                try db.execute(
                    sql: "UPDATE artifacts SET created_at = ?, updated_at = ?, opened_at = ? WHERE title = ?",
                    arguments: [now.timeIntervalSince1970 - made, now.timeIntervalSince1970 - changed,
                                opened.map { now.timeIntervalSince1970 - $0 }, title])
            }
        }
    }

    static func store(variant: String) -> Seeded {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tandem-artifact-shot-\(UUID().uuidString.lowercased())", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let repository = try? LocalChatRepository(inMemory: true, artifactDirectory: directory) else {
            return Seeded(store: ChatStore(), selection: nil)
        }
        let store = ChatStore(
            nativeConfig: nil, nativeTransport: nil, repository: repository,
            attachmentStore: NativeAttachmentStore(directory: directory),
            artifactPersistenceEnabled: false)
        store.section = .artifacts
        guard variant != "artifacts-empty" else {
            store.reloadArtifacts()
            return Seeded(store: store, selection: nil)
        }
        let conversation = Conversation(id: "shot-greenhouse", title: "Greenhouse plan", messages: [], updatedAt: Date())
        try? repository.saveConversation(conversation)
        store.conversations = [conversation]

        func record(_ draft: ArtifactDraft, revising: String? = nil) -> ArtifactVersion? {
            let version = try? repository.recordArtifact(draft, revising: revising)
            Thread.sleep(forTimeInterval: 0.01)
            return version
        }

        _ = record(ArtifactDraft(
            kind: .canvas, title: "Planting calendar", conversationID: nil, originTitle: nil, messageID: nil,
            sourceKey: "shot:canvas", data: Data(canvasText.utf8), mime: "text/markdown", fileExtension: "md",
            details: ArtifactDetails(canvasType: .markdown)))
        var trashedDetails = ArtifactDetails(filePath: "~/Documents/Garden/old-seed-list.txt", changeKind: .trashed)
        trashedDetails.contentAvailable = false
        let trashed = record(ArtifactDraft(
            kind: .fileChange, title: "old-seed-list.txt", conversationID: conversation.id, originTitle: conversation.title,
            messageID: nil, sourceKey: "shot:trash", data: Data(), mime: "text/plain", fileExtension: "txt",
            details: trashedDetails))
        let fileChange = record(ArtifactDraft(
            kind: .fileChange, title: "beds.md", conversationID: conversation.id, originTitle: conversation.title,
            messageID: nil, sourceKey: "shot:file", data: Data(afterText.utf8), mime: "text/markdown", fileExtension: "md",
            details: ArtifactDetails(filePath: "~/Documents/Garden/beds.md", changeKind: .edited, beforeText: beforeText)))
        let image = record(ArtifactDraft(
            kind: .image, title: "a-small-glass-greenhouse-at-dusk-1024x640", conversationID: conversation.id, originTitle: conversation.title,
            messageID: nil, sourceKey: "shot:image", data: gradientPNG(), mime: "image/png", fileExtension: "png",
            details: ArtifactDetails(prompt: "A small glass greenhouse at dusk", imageSize: "1024x640")))
        let sources = [
            PulseSource(n: 1, title: "Extension guide to cold frames", url: "https://example.org/cold-frames"),
            PulseSource(n: 2, title: "Polycarbonate glazing basics", url: "https://example.com/glazing"),
        ]
        let first = record(ArtifactDraft(
            kind: .document, title: "Greenhouse heating options", conversationID: conversation.id,
            originTitle: conversation.title, messageID: nil, sourceKey: "shot:doc:1", data: Data(reportDraft.utf8),
            mime: "text/markdown", fileExtension: "md", details: ArtifactDetails(sources: sources)))
        let document = record(ArtifactDraft(
            kind: .document, title: "Greenhouse heating options", conversationID: conversation.id,
            originTitle: conversation.title, messageID: nil, sourceKey: "shot:doc:2", data: Data(reportRevised.utf8),
            mime: "text/markdown", fileExtension: "md", details: ArtifactDetails(sources: sources)),
            revising: first?.artifactID)
        if variant == "artifacts-edited", let document {
            _ = try? repository.saveDocumentEdit(
                artifactID: document.artifactID, text: reportRevised.replacingOccurrences(of: "four dark water barrels", with: "six dark water barrels"),
                from: document.id, force: false)
            Thread.sleep(forTimeInterval: 0.01)
        }
        let citedCode = record(ArtifactDraft(
            kind: .document, title: "Heater controller notes", conversationID: conversation.id,
            originTitle: conversation.title, messageID: nil, sourceKey: "shot:doc:code", data: Data(citedCodeText.utf8),
            mime: "text/markdown", fileExtension: "md", details: ArtifactDetails(sources: sources)))
        let recovered = record(ArtifactDraft(
            kind: .document, title: "Cold frame timing", conversationID: conversation.id,
            originTitle: conversation.title, messageID: nil, sourceKey: "shot:doc:recovered", data: Data(recoveredText.utf8),
            mime: "text/markdown", fileExtension: "md"))
        let ambiguous = record(ArtifactDraft(
            kind: .document, title: "Seed order", conversationID: conversation.id,
            originTitle: conversation.title, messageID: nil, sourceKey: "shot:doc:ambiguous", data: Data(ambiguousText.utf8),
            mime: "text/markdown", fileExtension: "md"))
        spread(repository)
        store.reloadArtifacts()
        let selection: String?
        switch variant.replacingOccurrences(of: "-narrow", with: "") {
        case "artifacts-cited-code": selection = citedCode?.artifactID
        case "artifacts-recovered": selection = recovered?.artifactID
        case "artifacts-ambiguous": selection = ambiguous?.artifactID
        case "artifacts-image": selection = image?.artifactID
        case "artifacts-file-change": selection = fileChange?.artifactID
        case "artifacts-trashed": selection = trashed?.artifactID
        default: selection = document?.artifactID
        }
        switch variant {
        case "artifacts-grid", "artifacts-grid-narrow", "artifacts-focus": return Seeded(store: store, selection: nil, layout: .grid)
        case "artifacts-list", "artifacts-list-narrow", "artifacts-list-focus": return Seeded(store: store, selection: nil, layout: .list)
        case "artifacts-sort-name": return Seeded(store: store, selection: nil, sort: .name, layout: .list)
        case "artifacts-filter-images": return Seeded(store: store, selection: nil, filter: .image, layout: .grid)
        case "artifacts-no-results": return Seeded(store: store, selection: nil, search: "zucchini trellis", layout: .grid)
        case "artifacts-saved":
            return Seeded(store: store, selection: selection,
                          notice: .saved(id: UUID(), title: "Greenhouse heating options", fileName: "Greenhouse heating options.md"))
        case "artifacts-save-failed", "artifacts-save-missing":
            guard let document else { return Seeded(store: store, selection: selection) }
            let attempt = ArtifactExportAttempt(
                id: UUID(), artifactID: document.artifactID, title: "Greenhouse heating options", version: document,
                destination: directory.appendingPathComponent("Greenhouse heating options.md"))
            let problem: ArtifactExportProblem = variant == "artifacts-save-missing" ? .sourceMissing : .notAllowed
            return Seeded(store: store, selection: selection, notice: .failed(attempt, problem))
        default: return Seeded(store: store, selection: selection)
        }
    }

    static func chatImage(variant: String) -> AnyView {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tandem-chat-image-shot", isDirectory: true)
        try? FileManager.default.removeItem(at: directory)
        let attachments = NativeAttachmentStore(directory: directory)
        guard let attachment = try? attachments.save(data: gradientPNG(), preferredName: "a-small-glass-greenhouse-at-dusk-1024x640.png"),
              let source = attachment.fileName.flatMap(attachments.url(for:)) else { return AnyView(EmptyView()) }
        let notice: ArtifactExportNotice
        if variant == "chats-image-save-failed" {
            let attempt = ArtifactExportAttempt(
                id: UUID(), title: attachment.name, source: .image(source),
                destination: directory.appendingPathComponent(attachment.name))
            notice = .failed(attempt, .notAllowed)
        } else {
            notice = .savedImage(id: UUID(), fileName: attachment.name)
        }
        return AnyView(GeneratedImageView(attachment: attachment, store: attachments, initialNotice: notice)
            .padding(28).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
    }

    static func imageReveal(frames: [Double]) -> AnyView {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tandem-image-reveal-shot", isDirectory: true)
        try? FileManager.default.removeItem(at: directory)
        let attachments = NativeAttachmentStore(directory: directory)
        guard let attachment = try? attachments.save(data: gradientPNG(), preferredName: "a-small-glass-greenhouse-at-dusk-1024x640.png"),
              let data = try? JSONEncoder().encode(attachment),
              let object = try? JSONSerialization.jsonObject(with: data),
              let encoded = try? JSONSerialization.data(withJSONObject: ["image": object]) else { return AnyView(EmptyView()) }
        func activity(_ index: Int) -> NativeToolActivity {
            NativeToolActivity(
                id: "reveal-\(index)", toolID: NativeImageTools.toolID, name: NativeImageTools.toolName,
                title: NativeImageTools.title, round: 1, request: "{\"prompt\":\"a small glass greenhouse at dusk\",\"size\":\"1024x640\"}",
                result: String(decoding: encoded, as: UTF8.self), state: .succeeded, confirmationRequired: false,
                progress: NativeToolProgress(completed: 40, total: 40, label: "Step 40 of 40"))
        }
        return AnyView(
            VStack(alignment: .leading, spacing: 24) {
                ForEach(Array(frames.enumerated()), id: \.offset) { index, amount in
                    ImageRevealView(activity: activity(index), store: attachments, frozen: amount)
                }
            }
            .padding(28).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
    }

    private static func gradientPNG() -> Data {
        let width = 1024
        let height = 640
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return Data() }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let rect = NSRect(x: 0, y: 0, width: width, height: height)
        NSGradient(colors: [
            NSColor(srgbRed: 0.16, green: 0.12, blue: 0.22, alpha: 1),
            NSColor(srgbRed: 0.78, green: 0.45, blue: 0.27, alpha: 1),
            NSColor(srgbRed: 0.96, green: 0.80, blue: 0.55, alpha: 1),
        ])?.draw(in: rect, angle: 90)
        NSColor(srgbRed: 0.10, green: 0.14, blue: 0.12, alpha: 1).setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: width, height: 150)).fill()
        NSColor(srgbRed: 1, green: 0.93, blue: 0.75, alpha: 0.85).setFill()
        let house = NSBezierPath()
        house.move(to: NSPoint(x: 360, y: 150))
        house.line(to: NSPoint(x: 360, y: 300))
        house.line(to: NSPoint(x: 512, y: 390))
        house.line(to: NSPoint(x: 664, y: 300))
        house.line(to: NSPoint(x: 664, y: 150))
        house.close()
        house.fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:]) ?? Data()
    }

    private static let reportDraft = """
        ## Summary

        A small hobby greenhouse can stay frost free with passive thermal mass and a thermostat heater [1].
        """

    private static let reportRevised = """
        ## Summary

        A small hobby greenhouse stays frost free through most winters with passive thermal mass, \
        such as water barrels along the north wall, backed by a small thermostat heater for the coldest nights [1].

        ## Glazing

        Twin wall polycarbonate holds heat noticeably better than single pane glass and is far less likely \
        to crack under snow load [2]. It diffuses light too, which keeps seedlings from scorching in early spring.

        ## Recommendation

        - Line the north wall with four dark water barrels.
        - Use twin wall polycarbonate on the roof and south face.
        - Add a 1500 watt heater set to 4 °C as a backstop [1][2].

        ## Sources

        1. Extension guide to cold frames
        2. Polycarbonate glazing basics
        """

    private static let citedCodeText = """
        ## Heater controller

        A thermostat outlet keeps the heater off until the air drops below 4 °C [1].

        ```python
        readings = [3.5, 4.2]
        if readings[1] < 4:
            print("heater on [1]")
        ```

        Run the controller on its own circuit, away from the grow lights [2].
        """

    private static let recoveredText = """
        ## Cold frame timing

        Cold frames extend the season by about three weeks at each end [1]. Twin wall lids hold heat \
        better than single glass [2].

        Open the lids on sunny days above 10 °C so seedlings don't cook [1][2].

        ## Sources

        1. Cold frame season guide (https://example.org/cold-frame-season)
        2. https://example.com/twin-wall-lids
        """

    private static let ambiguousText = """
        ## Seed order

        Order the onion sets early [1] and the leeks before spring [2].

        ## Sources

        1. https://example.org/onion-sets
        2. Leek growers notes
        """

    private static let canvasText = """
        # Planting calendar

        | Crop | Start indoors | Transplant |
        | --- | --- | --- |
        | Tomatoes | March | May |
        | Peppers | February | May |
        """

    private static let beforeText = """
        # Raised beds

        ## North bed
        - Garlic
        - Onions

        ## South bed
        - Tomatoes
        - Basil

        Water every other day.
        """

    private static let afterText = """
        # Raised beds

        ## North bed
        - Garlic
        - Leeks
        - Onions

        ## South bed
        - Tomatoes
        - Peppers
        - Basil

        Water every morning in July and August.
        """
}
