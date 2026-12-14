import Foundation

@MainActor
enum ImageRevealSelftest {
    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NativeTaskFixture.Failure.assertion("Image reveal: " + message) }
    }

    static func picture(_ file: String) -> MessageAttachment {
        MessageAttachment(id: UUID(), name: file, ext: "PNG", isImage: true, fileName: file, mime: "image/png", byteSize: 10)
    }

    static func request(_ id: String, state: NativeToolActivityState, image: MessageAttachment? = nil, size: String = "1024x640",
                        toolName: String = NativeImageTools.toolName) -> NativeToolActivity {
        var result: String? = nil
        if let image, let data = try? JSONEncoder().encode(image), let object = try? JSONSerialization.jsonObject(with: data),
           let encoded = try? JSONSerialization.data(withJSONObject: ["image": object]) {
            result = String(decoding: encoded, as: UTF8.self)
        } else if state == .succeeded {
            result = "{\"message\":\"done\"}"
        }
        return NativeToolActivity(
            id: id, toolID: NativeImageTools.toolID, name: toolName, title: NativeImageTools.title, round: 1,
            request: "{\"prompt\":\"a greenhouse at dusk\",\"size\":\"\(size)\"}", result: result, state: state,
            confirmationRequired: false, progress: NativeToolProgress(completed: 10, total: 40, label: "Step 10 of 40"))
    }

    static func once(_ message: Message, companionThread: Bool) -> [String: Int] {
        let visible = NativeTaskTranscript.visibleActivities(in: message, companionThread: companionThread)
        var count: [String: Int] = [:]
        for activity in visible where ImageReveal.drawn(activity) {
            if let file = NativeImageTools.attachment(from: activity)?.fileName { count[file, default: 0] += 1 }
        }
        for attachment in ImageReveal.loose(message.attachments, activities: visible) {
            if let file = attachment.fileName { count[file, default: 0] += 1 }
        }
        return count
    }

    static func run() throws {
        let dusk = picture("greenhouse-at-dusk-1024x640.png")
        let pending = request("call-1", state: .pending)
        try require(ImageReveal.drawn(pending) && ImageReveal.revealedFiles([pending]).isEmpty,
                    "a request still being made is drawn as its progress, and claims no image yet")
        let done = request("call-1", state: .succeeded, image: dusk)
        try require(ImageReveal.drawn(done) && ImageReveal.revealedFiles([done]) == [dusk.fileName ?? ""],
                    "a finished request is drawn with the image its own result names")
        try require(ImageReveal.loose([dusk], activities: [done]).isEmpty && ImageReveal.loose([dusk], activities: [pending]) == [dusk],
                    "the image is drawn by its request and not again below it, and an image whose request is still running stays where it was")
        let noImage = request("call-2", state: .succeeded)
        let failed = request("call-3", state: .failed)
        let canceled = request("call-4", state: .canceled)
        let otherTool = request("call-5", state: .pending, toolName: "web_search")
        try require(!ImageReveal.drawn(noImage) && !ImageReveal.drawn(failed) && !ImageReveal.drawn(canceled) && !ImageReveal.drawn(otherTool),
                    "a finished request with no image, a failed or canceled one, and another tool keep their own rows")
        try require(ImageReveal.loose([dusk], activities: [noImage, failed, canceled]) == [dusk],
                    "an image no visible request drew is still drawn on its own")

        let second = picture("greenhouse-at-dawn-1024x1024.png")
        let dropped = MessageAttachment(id: UUID(), name: "plan.png", ext: "PNG", isImage: true, fileName: "plan.png")
        let note = MessageAttachment(id: UUID(), name: "notes.txt", ext: "TXT", isImage: false, fileName: "notes.txt")
        var reply = Message(role: .assistant, text: "Here are both pictures.")
        reply.toolActivities = [done, request("call-6", state: .succeeded, image: second, size: "1024x1024"), request("call-7", state: .pending)]
        reply.attachments = [dusk, second, dropped, note]
        let counted = once(reply, companionThread: false)
        try require(counted == [dusk.fileName ?? "": 1, second.fileName ?? "": 1, "plan.png": 1],
                    "each image is drawn exactly once, by its own request or on its own, and two requests never swap images: \(counted)")
        let companion = once(reply, companionThread: true)
        try require(companion == [dusk.fileName ?? "": 1, second.fileName ?? "": 1, "plan.png": 1],
                    "in the companion conversation, where steps aren't shown, every image is still drawn once: \(companion)")

        try require(ImageReveal.animates(startedPending: true, reduceMotion: false), "an image finishing while its progress is on screen fades in")
        try require(!ImageReveal.animates(startedPending: false, reduceMotion: false),
                    "an image already finished when it is first shown, as on reopening a chat, appears with no reveal")
        try require(!ImageReveal.animates(startedPending: true, reduceMotion: true), "with Reduce Motion the progress is swapped straight for the image")

        func phase(image: Bool = true, pending: Bool = true, missing: Bool = false, decoded: Bool = false, settled: Bool = false,
                   lifted: Bool = false, frozen: Double? = nil) -> ImageReveal.Phase {
            ImageReveal.phase(hasImage: image, startedPending: pending, missing: missing, decoded: decoded, settled: settled,
                              lifted: lifted, frozen: frozen)
        }
        try require(phase(image: false) == .placeholder, "while the image is being made, its progress shows")
        try require(phase() == .placeholder, "a finished image that isn't decoded yet keeps the progress in its frame")
        try require(phase(decoded: true) == .placeholder, "a decoded image fades in over the progress before anything moves")
        try require(phase(decoded: true, settled: true) == .finished(lifted: false),
                    "when the fade ends the finished image takes over with the title's room kept, so nothing jumps")
        try require(phase(decoded: true, settled: true, lifted: true) == .finished(lifted: true), "then the title's room closes up")
        try require(phase(missing: true) == .missing, "an image that can't be read says so instead of holding the progress")
        try require(phase(pending: false) == .saved && phase(pending: false, missing: true) == .saved,
                    "a chat reopened from history shows the saved image as before")
        try require(phase(decoded: true, frozen: 0.5) == .placeholder && phase(decoded: true, frozen: 1) == .finished(lifted: true),
                    "a still picture of the reveal shows the fade, then the settled image")

        let wide = ImageGenerationPlaceholder.box(for: done)
        let tall = ImageGenerationPlaceholder.box(for: request("call-8", state: .pending, size: "256x2048"))
        try require(abs(wide.width / wide.height - 1.6) < 0.01 && wide.width <= ImageGenerationPlaceholder.maxWidth,
                    "the frame takes the requested shape within the size limit")
        try require(tall.height <= ImageGenerationPlaceholder.maxHeight && abs(tall.width / tall.height - 0.125) < 0.01,
                    "a tall request keeps its shape inside the height limit")
    }
}
