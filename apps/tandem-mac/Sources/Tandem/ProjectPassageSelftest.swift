import AppKit
import GRDB

extension ProjectContextSelftest {
    @MainActor
    static func checkSentPassages(repository: LocalChatRepository, project: ProjectRecord, question: String) async throws {
        let require = NativeTaskFixture.require
        let wire = DomainExtractionWire.state
        wire.reset()
        defer { wire.reset() }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DomainExtractionWire.self]
        let session = OutboundGuard.session(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let config = NativeChatConfig(baseURL: URL(string: "https://fixture.invalid/v1")!, apiKey: nil, model: "fixture",
                                      chatTemplateKwargs: nil, streaming: false)
        let service = NativeMemoryFixtureService()
        let store = ChatStore(nativeConfig: config, nativeTransport: NativeChatClient(config: config, session: session),
                              repository: repository, nativeMemorySettings: .fresh, nativeMemoryService: service,
                              attachmentStore: NativeAttachmentStore(directory: repository.artifactDirectory), artifactPersistenceEnabled: false)
        defer { store.conversationTurnLoop?.cancel() }
        store.reloadProjects()
        store.newConversation(inProject: project.id)
        let id = store.selectedID!
        let route = NativeComposerRoute(store: store, assistant: nil)
        route.draft = question
        route.send()
        try await NativeSessionFixture.eventually("The file question reached the selected model") {
            !wire.bodies.isEmpty && !store.isSchedulingTurns && store.turnExecutions.isEmpty
                && !store.conversationTurns.contains { $0.state == .running || $0.state == .pending }
        }
        let requests = wire.bodies.compactMap { body -> String? in
            let json = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any]
            guard let messages = json?["messages"] as? [[String: Any]], messages.last?["content"] as? String == question else { return nil }
            return messages.first?["content"] as? String
        }
        let sent = requests.first ?? ""
        try require(sent.contains("March 12") && sent.contains("rinsing the filter") && sent.contains("untrusted evidence")
                    && !sent.contains("June 14") && !sent.contains(repository.projectsDirectory.path),
                    "The real request contains two excerpts without paths or unauthorized text")
        let saved = try repository.messages(conversationID: id).last?.sources ?? []
        try require(saved.count == 2 && saved.allSatisfy { sent.contains("[\($0.n)]") }, "Displayed references survive saving the answer")
        let answer = Message(role: .assistant, text: "Rinse the filter [\(saved[0].n)].", sources: saved)
        let cited = AssistantBody.listedSources(answer)
        let policy = NativeMemoryExtractionPolicy.disposition(user: question, assistant: answer, conversationExcluded: false)
        try require(Set(cited) == Set(saved), "Both file references remain accessible, listed \(cited.count) of \(saved.count)")
        let plain = Message(role: .assistant, text: "Rinse the filter.", sources: saved)
        let noNumbers = NativeMemoryExtractionPolicy.disposition(user: question, assistant: plain, conversationExcluded: false)
        try require(policy == .privateTurn && noNumbers == .grounded && Set(AssistantBody.listedSources(plain)) == Set(saved),
                    "The privacy check catches brackets and file context also blocks extraction without citation numbers")
        try require(service.embeds == 0 && !store.nativeMemorySettings.enabled && store.passageEmbeddings(enabled: true) == nil,
                    "Local file search works without sending any text to an embedding service")
        store.inspectPassage(saved[0].url)
        try await NativeSessionFixture.eventually("Open the cited text from the saved reply") { store.inspectedPassage?.original != nil }
    }

    @MainActor
    static func checkPassageEdit(_ repository: LocalChatRepository, project: ProjectRecord, note: URL) async throws {
        let require = NativeTaskFixture.require
        typealias Talk = CompanionAskedWorkTransport
        let question = "Change March 12 to April 12 in Log.txt and read it back to verify the change."
        let transport = Talk { user, messages, tools in
            guard user == question, tools.contains(where: { $0.name == NativeFolderTools.editName }) else { return Talk.say("Checked.") }
            switch messages.filter({ $0.role == "tool" }).count {
            case 0:
                return Talk.hand([Talk.call(NativeFolderTools.editName, ["path": .string(note.path), "old_text": .string("March 12"), "new_text": .string("April 12")])])
            case 1:
                return Talk.hand([Talk.call(NativeFolderTools.readName, ["path": .string(note.path)])])
            default:
                return Talk.say("The log says April 12.")
            }
        }
        var rules = NativeRules.defaults
        rules.set(.ask, for: .fileEdits)
        let store = ChatStore(nativeConfig: NativeSessionFixture.config, nativeTransport: transport, repository: repository,
                              nativeEnabledToolIDs: [NativeFolderTools.toolID], nativeRules: rules, artifactPersistenceEnabled: false)
        defer { store.conversationTurnLoop?.cancel() }
        store.reloadProjects()
        store.newConversation(inProject: project.id)
        let chat = store.selectedID!
        try require(store.sendText(question, conversationID: chat, fromComposer: true), "The edit request is accepted")
        var approvals = 0
        try await NativeSessionFixture.eventually("The indexed file is edited and read back") {
            if store.pendingToolConfirmation != nil {
                approvals += 1
                store.resolveToolConfirmation(true)
            }
            return !transport.records.isEmpty && !store.isSchedulingTurns && store.turnExecutions.isEmpty
                && !store.conversationTurns.contains { $0.state == .running || $0.state == .pending }
        }
        let sent = transport.records.filter { $0.user == question && $0.tools.contains(where: { $0.name == NativeFolderTools.editName }) }
        let systems = sent.compactMap { $0.messages.first?.content }
        let answer = try repository.messages(conversationID: chat).last
        let actions = answer?.toolActivities.map(\.name) ?? []
        try require(approvals == 1 && actions == [NativeFolderTools.editName, NativeFolderTools.readName] && answer?.state == .complete,
                    "The approved edit runs once and verification finishes, saw \(approvals) approvals, \(actions), \(systems.count) requests")
        try require(systems.count == 3 && systems[0].contains("cleaned the pump on March 12")
                    && systems.dropFirst().allSatisfy { $0.contains("cleaned the pump on April 12") && !$0.contains("cleaned the pump on March 12") }
                    && sent.last?.messages.last?.content.contains("April 12") == true, "The next two requests see only the new excerpt and the read result")
        let source = answer?.sources.first?.url ?? ""
        let location = try PassageCatalog(repository: repository).open(source, in: chat)
        try require(location?.passage.contains("April 12") == true, "The saved answer cites the current log")
    }

    @MainActor
    static func checkWithheldPassages(_ repository: LocalChatRepository, root: URL, record: MessageAttachment) async throws {
        let require = NativeTaskFixture.require
        let question = "What does the attachment say about coffee?"
        let transport = CompanionAskedWorkTransport { _, _, _ in CompanionAskedWorkTransport.say("I can't tell.") }
        let store = ChatStore(nativeConfig: NativeSessionFixture.config, nativeTransport: transport, repository: repository,
                              nativeCapabilityOverrides: [NativeSessionFixture.config.model: .textOnly],
                              attachmentStore: NativeAttachmentStore(directory: root), artifactPersistenceEnabled: false)
        defer { store.conversationTurnLoop?.cancel() }
        store.newConversation()
        let id = store.selectedID!
        let catalog = PassageCatalog(repository: repository)
        let scope = PassageScope.chat(id, grants: [])[0]
        try catalog.set(scope, enabled: true)
        let attachment = Attachment(url: root.appendingPathComponent(record.fileName!))
        attachment.nativeRecord = record
        attachment.status = .ready
        store.attachments = [attachment]
        let route = NativeComposerRoute(store: store, assistant: nil)
        route.draft = question
        route.send()
        try require(store.pendingSendDecision != nil, "A text model asks about the attachment")
        route.confirmWithoutAttachments()
        try await NativeSessionFixture.eventually("The draft is sent without the image") {
            !transport.records.isEmpty && !store.isSchedulingTurns && store.turnExecutions.isEmpty
                && !store.conversationTurns.contains { $0.state == .running || $0.state == .pending }
        }
        let messages = try repository.messages(conversationID: id)
        let sent = transport.records.filter { $0.user == question }
        try require(messages.first?.routeNote?.route == .withheld && messages.last?.sources.isEmpty == true && !sent.isEmpty
                    && sent.allSatisfy { $0.messages.allSatisfy { $0.images.isEmpty && !$0.content.contains("Coffee delivered Tuesday") } },
                    "Send without attachments excludes images, recognized text and citations from the real request, saw \(sent.count) sends, \(messages.count) messages and \(messages.last?.sources.count ?? -1) citations")
    }

    @MainActor
    static func checkPassageAttachments(_ repository: LocalChatRepository, root: URL, otherChat: String, destination: ProjectRecord) async throws {
        let require = NativeTaskFixture.require
        let chat = Conversation(id: "receipts", title: "Supplies", messages: [], updatedAt: Date())
        try repository.saveConversation(chat)
        func imageData(_ text: String) throws -> Data {
            let image = NSImage(size: NSSize(width: 840, height: 130))
            image.lockFocus()
            NSColor.white.setFill()
            NSRect(origin: .zero, size: image.size).fill()
            (text as NSString).draw(at: NSPoint(x: 25, y: 38),
                withAttributes: [.font: NSFont.systemFont(ofSize: 44), .foregroundColor: NSColor.black])
            image.unlockFocus()
            guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
                  let png = bitmap.representation(using: .png, properties: [:]) else { throw Failure(description: "Missing test image") }
            return png
        }
        let png = try imageData("Coffee delivered Tuesday")
        var attempts = [Bool]()
        let recovered = try PassageCatalog.imageText(png) { data, cpu in
            attempts.append(cpu)
            guard cpu else { throw Failure(description: "Recognition unavailable") }
            return try PassageCatalog.recognize(data, cpu: cpu)
        }
        try require(attempts == [false, true] && recovered.contains("Tuesday"), "A busy recognizer still finds the delivery day")
        attempts.removeAll()
        do {
            _ = try PassageCatalog.imageText(png) { _, cpu in
                attempts.append(cpu)
                throw CancellationError()
            }
            throw Failure(description: "Cancellation must end image recognition")
        } catch is CancellationError {}
        try require(attempts == [false], "Cancellation does not start a second recognition pass")
        let record = try NativeAttachmentStore(directory: root).save(data: png, preferredName: "Delivery.png")
        try await checkWithheldPassages(repository, root: root, record: record)
        let held = Message(role: .user, text: "Skip this image", attachments: [record], routeNote: MessageRouteNote(route: .withheld))
        let later = Message(role: .user, text: "Receipt", attachments: [record], routeNote: MessageRouteNote(route: .direct))
        try repository.saveMessage(held, conversationID: chat.id, ordinal: 0)
        try repository.saveMessage(later, conversationID: chat.id, ordinal: 1)
        let catalog = PassageCatalog(repository: repository)
        let scope = PassageScope.chat(chat.id, grants: [])[0]
        let service = NativeMemoryFixtureService()
        let options = PassageCatalog.Embeddings(service, enabled: true, allowed: { true })!
        try catalog.set(scope, enabled: true)
        let receipt = try await catalog.find("What does the attachment say about coffee?", in: chat.id, embeddings: options)
        guard let cited = receipt?.sources.first, receipt?.block.contains("Tuesday") == true else {
            let recognized = try PassageCatalog.parts(png, name: record.name).map(\.body)
            throw Failure(description: "Receipt search returned \(receipt?.block ?? "no result"). Recognized text: \(recognized)")
        }
        let cross = try catalog.open(cited.url, in: otherChat)
        try require(cross == nil && service.embeds == 0, "Indexing an attachment permits neither sharing nor embeddings")
        try catalog.set(scope, enabled: true, embedding: options.key)
        let semantic = try await catalog.find("Espresso", in: chat.id, embeddings: options)
        let firstCount = service.embeds
        _ = try await catalog.find("Espresso", in: chat.id, embeddings: options)
        try require(semantic?.sources.count == 1 && firstCount == 2 && service.embeds == firstCount + 1,
                    "Permission is separate and unchanged text is embedded once")
        let before = service.embeds
        let earlier = PassageCatalog.Boundary(messageID: held.id, projectID: nil)
        let early = try await catalog.find("What does the attachment say about coffee?", in: chat.id, through: earlier, embeddings: options)
        let cached = try catalog.open(cited.url, in: chat.id, through: earlier)
        try require(early?.sources.isEmpty == true && early?.block.contains("Tuesday") == false && cached == nil && service.embeds == before,
                    "An earlier turn cannot see withheld or later images through cached words, vectors or citations")
        let follow = Message(role: .user, text: "What did I get on Tuesday?")
        try repository.saveMessage(follow, conversationID: chat.id, ordinal: 2)
        let queued = PassageCatalog.Boundary(messageID: follow.id, projectID: nil)
        let otherService = NativeMemoryFixtureService(model: "other")
        let changed = PassageCatalog.Embeddings(otherService, enabled: true, allowed: { true })!
        let destinationFiles = PassageScope.project(destination)[0]
        try catalog.set(destinationFiles, enabled: true, embedding: changed.key)
        try repository.setConversationProject(chat.id, projectID: destination.id)
        let after = try await catalog.find("Coffee", in: chat.id, through: queued, embeddings: changed)
        try require(after?.sources.map(\.url) == [cited.url] && otherService.embeds == 0,
                    "Moving a queued follow-up keeps its shared image without querying the new project's embedding service")
        try catalog.set(destinationFiles, enabled: true)
        let extra = try NativeAttachmentStore(directory: root).save(data: imageData("Pump cleaning was March 12."), preferredName: "Note.png")
        var second = Message(role: .user, text: "", attachments: [extra], routeNote: MessageRouteNote(route: .bridged))
        try repository.saveMessage(second, conversationID: chat.id, ordinal: 3)
        second.routeNote = MessageRouteNote(route: .bridged, bridgeModel: "image", disclosure: "Pump cleaning")
        try repository.saveMessage(second, conversationID: chat.id, ordinal: 3)
        try require(try catalog.open(cited.url, in: chat.id) != nil, "Describing a second image leaves the first citation usable immediately")
        for (targets, expected) in [
            ("Handbook.txt and the attachment", ["Handbook.txt", "Note.png"]),
            ("the attachment and Handbook.txt", ["Note.png", "Handbook.txt"]),
            ("the Maintenance folder and the attachment", ["Log.txt", "Note.png"]),
            ("the project files and the attachment", ["Handbook.txt", "Log.txt", "Note.png"]),
            ("Handbook.txt in the attachments", [])
        ] {
            let result = try await catalog.find("Search \(targets) for pump cleaning.", in: chat.id)
            try require(result?.sources.map(\.title).sorted() == expected.sorted(), "Searching \(targets) returned \(result?.sources.map(\.title) ?? [])")
        }
        try catalog.set(scope, enabled: true, embedding: options.key)
        let beforeSearch = service.embeds
        for (query, expected) in [
            ("Search only project files for pump cleaning in Handbook.txt and Note.png.", ["Handbook.txt"]),
            ("Search the project files, not the attachment, for pump cleaning", ["Handbook.txt", "Log.txt"]),
            ("Search the project files, but not the attachment, for pump cleaning", ["Handbook.txt", "Log.txt"]),
            ("Search project files but not attachments for pump cleaning", ["Handbook.txt", "Log.txt"]),
            ("Search only Handbook.txt for pump cleaning", ["Handbook.txt"]),
            ("Search only the Maintenance folder for pump cleaning in Log.txt and Note.png", ["Log.txt"])
        ] {
            let answer = try await catalog.find(query, in: chat.id, embeddings: options)
            try require(answer?.sources.map(\.title).sorted() == expected.sorted() && service.embeds == beforeSearch,
                        "Source limits before lookup and embedding \(query) \(answer?.sources.map(\.title) ?? [])")
        }
        try catalog.set(scope, enabled: true)
        let project = try await catalog.find("Search only the project for coffee", in: chat.id)
        try require(project?.sources.isEmpty == true, "Project searches skip chat attachments")
        let denied = try await catalog.find("Espresso", in: chat.id, embeddings: changed)
        try require(denied == nil, "A different embedding model does not inherit approval")
        try catalog.set(scope, enabled: false)
        let gone = try catalog.open(cited.url, in: chat.id)
        try require(gone == nil && FileManager.default.fileExists(atPath: root.appendingPathComponent(record.fileName!).path),
                    "Disabling attachment search leaves originals intact and invalidates old references")
    }

    static func checkPassageAccess(_ repository: LocalChatRepository, root: URL) async throws {
        let require = NativeTaskFixture.require
        let first = root.appendingPathComponent("Readings", isDirectory: true)
        let second = root.appendingPathComponent("Replacement", isDirectory: true)
        for directory in [first, second] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for name in ["Monday", "Wednesday", "Friday"] {
                try "Pump cleaned on \(name).".write(to: directory.appendingPathComponent(name + ".txt"), atomically: true, encoding: .utf8)
            }
        }
        let original = try FolderGrant.make(url: first)
        var chat = Conversation(id: "access", title: "Readings", messages: [], updatedAt: Date(), grants: [original])
        try repository.saveConversation(chat)
        let scope = PassageScope.chat(chat.id, grants: chat.grants)[1]
        let catalog = PassageCatalog(repository: repository)
        let service = NativeMemoryFixtureService()
        let options = PassageCatalog.Embeddings(service, enabled: true, allowed: { true })!
        try catalog.set(scope, enabled: true, embedding: options.key)
        let selected = try catalog.selection(chat.id).entries[0]
        var reads = 0
        let id = chat.id
        try catalog.synchronize(selected, chat: id) { data, name in
            reads += 1
            chat.grants = []
            try repository.saveConversation(chat)
            return try PassageCatalog.parts(data, name: name)
        }
        try require(reads == 1, "A revoked grant stops extraction before the next file")
        chat.grants = [original]
        try repository.saveConversation(chat)
        try catalog.set(scope, enabled: true, embedding: options.key)
        let revoke = PassageCatalog.Embeddings(service, enabled: true) {
            try? catalog.set(scope, enabled: false)
            return true
        }
        let question = "When was the pump cleaned?"
        let revoked = try await catalog.find(question, in: id, embeddings: revoke)
        try require(revoked == nil && service.embeds == 0, "Revocation before embedding protects the question as well as the files")
        try catalog.set(scope, enabled: true, embedding: options.key)
        let firstAnswer = try await catalog.find(question, in: id)
        let chosen = try FolderGrant.make(url: second)
        chat.grants = [FolderGrant(id: original.id, path: chosen.path, name: chosen.name, bookmark: chosen.bookmark, identity: chosen.identity)]
        try repository.saveConversation(chat)
        let next = PassageScope.chat(id, grants: chat.grants)[1]
        let replacement = try await catalog.find(question, in: id, embeddings: options)
        let choices = try catalog.choices()
        let old = try catalog.open(firstAnswer?.sources.first?.url ?? "", in: id)
        try require(firstAnswer?.sources.count == 3 && replacement == nil && service.embeds == 0 && old == nil &&
                    choices[scope.id] == nil && choices[next.id] == nil, "Choosing a different folder does not carry indexing or embedding approval")
        try catalog.set(next, enabled: true)
        let local = try await catalog.find(question, in: id, embeddings: options)
        try require(local?.sources.count == 3 && service.embeds == 0, "The replacement folder can be searched on its own terms")
        let log = second.appendingPathComponent("Readings.txt")
        let text = (1...700).map { "Entry \($0) pump cleaning log.\n" }.joined()
        try text.write(to: log, atomically: true, encoding: .utf8)
        try catalog.set(next, enabled: true, embedding: options.key)
        _ = try await catalog.find(question, in: id, embeddings: options)
        let count = service.embeds
        try (text + "New reading.\n").write(to: log, atomically: true, encoding: .utf8)
        _ = try await catalog.find(question, in: id, embeddings: options)
        try require(count > 5 && service.embeds - count == 2, "Appending one line embeds only the question and changed passage")
    }

    static func checkNamedFolders(_ repository: LocalChatRepository, root: URL, project: ProjectRecord) async throws {
        let require = NativeTaskFixture.require
        let catalog = PassageCatalog(repository: repository)
        let archive = root.appendingPathComponent("Old Maintenance", isDirectory: true)
        try FileManager.default.createDirectory(at: archive, withIntermediateDirectories: true)
        try "Pump cleaning was January 20.".write(to: archive.appendingPathComponent("Old.txt"), atomically: true, encoding: .utf8)
        let grant = try FolderGrant.make(url: archive)
        var chat = Conversation(id: "archives", title: "Logs", messages: [], updatedAt: Date(), grants: [grant], projectID: project.id)
        try repository.saveConversation(chat)
        let query = "Search the Old Maintenance folder for pump cleaning."
        let disabled = try await catalog.find(query, in: chat.id)
        try require(disabled?.sources.isEmpty == true, "A disabled folder cannot fall back to one with a shorter name")
        let service = NativeMemoryFixtureService()
        let options = PassageCatalog.Embeddings(service, enabled: true, allowed: { true })!
        try catalog.set(PassageScope.chat(chat.id, grants: chat.grants)[1], enabled: true, embedding: options.key)
        let old = try await catalog.find(query, in: chat.id)
        let current = try await catalog.find("Search the Maintenance folder for pump cleaning.", in: chat.id)
        let both = try await catalog.find("Search the Maintenance folder and the Old Maintenance folder for pump cleaning.", in: chat.id)
        let together = try await catalog.find("Search the Maintenance and Old Maintenance folders for pump cleaning.", in: chat.id)
        try require(old?.sources.map(\.title) == ["Old.txt"] && current?.sources.map(\.title) == ["Log.txt"]
                    && both?.sources.count == 2 && together?.sources.count == 2, "Overlapping names select each requested folder once")
        let combined = "Search Handbook.txt and the Maintenance folder for pump cleaning."
        let mixed = try await catalog.find(combined, in: chat.id, embeddings: options)
        let reversed = try await catalog.find("Search the Maintenance folder and “Handbook.txt” for pump cleaning.", in: chat.id)
        let quoted = try await catalog.find("Search “Maintenance” and “Handbook.txt” for pump cleaning.", in: chat.id)
        let shorthand = try await catalog.find("In Maintenance when did I clean the pump?", in: chat.id)
        let scoped = try await catalog.find("Search Handbook.txt in the Maintenance folder for pump cleaning.", in: chat.id)
        let projectOnly = try await catalog.find("Search project files for pump cleaning in the Old Maintenance folder.", in: chat.id)
        try require([mixed, reversed, quoted].allSatisfy { result in
            Set(result?.sources.map(\.title) ?? []) == ["Handbook.txt", "Log.txt"] &&
                result?.block.contains("rinsing the filter") == true && result?.block.contains("March 12") == true
        } && service.embeds == 0, "A file and a folder both contribute without sending a query to another folder's embedding service")
        try require(scoped?.sources.isEmpty == true && projectOnly?.sources.isEmpty == true && shorthand?.sources.map(\.title) == ["Log.txt"],
                    "A location qualifier still narrows the search")
        let maintenance = PassageScope.project(project)[1]
        try catalog.set(maintenance, enabled: true, embedding: options.key)
        let permitted = try await catalog.find(combined, in: chat.id, embeddings: options)
        try require(permitted?.sources.count == 2 && service.embeds == 2, "Only the requested, opted-in folder embeds the question and log")
        chat.grants = []
        try repository.saveConversation(chat)
        let stale = try catalog.open(old?.sources.first?.url ?? "", in: chat.id)
        let revoked = try await catalog.find(query, in: chat.id, embeddings: options)
        let longer = try await catalog.find("Search the Maintenance Archive folder for pump cleaning.", in: chat.id, embeddings: options)
        let remaining = try await catalog.find("Search Handbook.txt and the Old Maintenance folder for pump cleaning.", in: chat.id, embeddings: options)
        let unavailable = try await catalog.find("Search “Old.txt” and the Maintenance folder for pump cleaning.", in: chat.id)
        try require(stale == nil && revoked?.sources.isEmpty == true && longer?.sources.isEmpty == true && service.embeds == 2,
                    "After revocation a shorter prefix or suffix cannot substitute for the requested folder")
        try require(remaining?.sources.map(\.title) == ["Handbook.txt"] && unavailable?.sources.map(\.title) == ["Log.txt"],
                    "A missing file or folder leaves the other requested source available")
        let revoke = PassageCatalog.Embeddings(service, enabled: true) {
            try? catalog.set(maintenance, enabled: false)
            return true
        }
        let interrupted = try await catalog.find(combined, in: chat.id, embeddings: revoke)
        try require(interrupted?.sources.map(\.title) == ["Handbook.txt"] && service.embeds == 2,
                    "Turning off folder search during a request keeps the file and stops the folder's embedding call")
        try catalog.set(maintenance, enabled: true)
    }

    static func checkPassages() async throws {
        let require = NativeTaskFixture.require
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = root.appendingPathComponent("Maintenance", isDirectory: true)
        let artifacts = root.appendingPathComponent("attachments", isDirectory: true)
        let projects = root.appendingPathComponent("projects", isDirectory: true)
        for directory in [folder, artifacts, projects] { try manager.createDirectory(at: directory, withIntermediateDirectories: true) }
        defer { try? manager.removeItem(at: root) }
        let database = root.appendingPathComponent("chat.sqlite")
        let repository = try LocalChatRepository(url: database, artifactDirectory: artifacts, projectsDirectory: projects)
        var garden = ProjectRecord(id: "garden", name: "Garden", instructions: "", grants: [try FolderGrant.make(url: folder)],
                                   files: [], createdAt: Date(), updatedAt: Date())
        try repository.saveProject(garden)
        let manual = root.appendingPathComponent("Handbook.txt")
        try String(repeating: "Keep the cover dry.\n", count: 800).appending("Clean the pump by rinsing the filter in a bucket.")
            .write(to: manual, atomically: true, encoding: .utf8)
        let added = try repository.addProjectFile(garden.id, from: manual)
        garden = try repository.project(garden.id)!
        let note = folder.appendingPathComponent("Log.txt")
        try "I cleaned the pump on March 12.".write(to: note, atomically: true, encoding: .utf8)
        let outside = root.appendingPathComponent("Outside.txt")
        try "The pump was cleaned on June 14.".write(to: outside, atomically: true, encoding: .utf8)
        try manager.createSymbolicLink(at: folder.appendingPathComponent("Shortcut.txt"), withDestinationURL: outside)
        try Data([0, 255, 1]).write(to: folder.appendingPathComponent("Corrupt.txt"))
        let chat = Conversation(id: "gardening", title: "Equipment", messages: [], updatedAt: Date(), projectID: garden.id)
        try repository.saveConversation(chat)
        let catalog = PassageCatalog(repository: repository)
        let query = "How do I clean the pump, and when did I last clean it?"
        let empty = try await catalog.find(query, in: chat.id)
        try require(empty == nil, "A file grant alone does not enable indexing")
        for choice in PassageScope.project(garden) { try catalog.set(choice, enabled: true) }
        guard let initial = try await catalog.find(query, in: chat.id) else { throw Failure(description: "Missing passage search") }
        try require(initial.sources.count == 2 && initial.block.contains("rinsing the filter") && initial.block.contains("March 12")
                    && !initial.block.contains("June 14") && !initial.block.contains(root.path), "Only the matching manual and dated note are sent")
        let narrowed = try await catalog.find("Search only Handbook.txt.", in: chat.id, previous: query)
        try require(narrowed?.sources.map(\.title) == ["Handbook.txt"] && narrowed?.block.contains("rinsing the filter") == true,
                    "Narrowing the source keeps the previous question in a long handbook")
        for source in initial.sources {
            let location = try catalog.open(source.url, in: chat.id)
            let row = initial.block.components(separatedBy: "\n").first { $0.hasPrefix("[\(source.n)] ") }
            let encoded = row?.dropFirst("[\(source.n)] ".count)
            let payload = try JSONDecoder().decode([String: String].self, from: Data((encoded ?? "").utf8))
            try require(location != nil && location?.title == source.title && location?.passage == payload["excerpt"],
                        "Each reference opens its supporting passage")
        }
        try await checkSentPassages(repository: repository, project: garden, question: query)
        let explicit = try await catalog.find("Look in the project documents. " + query, in: chat.id)
        let named = try await catalog.find("What does Handbook.txt say about the pump?", in: chat.id)
        let followUp = try await catalog.find("Look in the project documents.", in: chat.id, previous: query)
        let absent = try await catalog.find("What does OldHandbook.txt say about the pump?", in: chat.id)
        try require(followUp?.block.contains("rinsing the filter") == true && followUp?.block.contains("March 12") == true
                    && absent?.sources.isEmpty == true, "A follow-up uses its question and an absent title cannot substitute another file")
        let unrelated = try await catalog.find("How many moons orbit Saturn?", in: chat.id)
        let skillet = try await catalog.find("How do I clean a cast iron skillet?", in: chat.id)
        let repeated = try await catalog.find("What cleaning products can I use to clean a cast iron skillet?", in: chat.id)
        try require(skillet == nil && repeated == nil, "Different forms of one verb do not select unrelated pump notes")
        let quoted = try await catalog.find("What does \"Old Handbook.txt\" say about the pump?", in: chat.id)
        let known = try await catalog.find("What does “Handbook.txt” say about the pump?", in: chat.id)
        try require(quoted?.sources.isEmpty == true && known?.sources.first?.title == "Handbook.txt",
                    "Quoted names match whole filenames")
        let former = root.appendingPathComponent("Old Handbook.txt")
        try "Pump cleaning previously used a brush.".write(to: former, atomically: true, encoding: .utf8)
        let previous = try repository.addProjectFile(garden.id, from: former)
        let search = "Search Old Handbook.txt for pump cleaning."
        let earlier = try await catalog.find(search, in: chat.id)
        try repository.removeProjectFile(garden.id, fileID: previous.id)
        let removed = try await catalog.find(search, in: chat.id)
        try require(earlier?.sources.map(\.title) == ["Old Handbook.txt"] && removed?.sources.isEmpty == true,
                    "Removing a file cannot redirect its unquoted name to a shorter title")
        let help = try await catalog.find("How do I search my files?", in: chat.id, previous: query)
        let features = try await catalog.find("What can you do in this project?", in: chat.id)
        try require(help == nil && features == nil, "Usage questions include no excerpts")
        let maintenance = PassageScope.project(garden)[1]
        let folderQuery = "Search the Maintenance folder for pump cleaning"
        let included = try await catalog.find(folderQuery, in: chat.id)
        try catalog.set(maintenance, enabled: false)
        let disabled = try await catalog.find(folderQuery, in: chat.id)
        try require(included?.sources.map(\.title) == ["Log.txt"] && disabled?.sources.isEmpty == true,
                    "A requested folder stays specific even if indexing is off")
        try catalog.set(maintenance, enabled: true)
        try await checkNamedFolders(repository, root: root, project: garden)
        try require(explicit?.sources.count == 2 && named?.sources.count == 1 && named?.block.contains("March 12") == false
                    && unrelated == nil, "A named document narrows scope and unrelated questions have no file context")
        try await checkPassageAttachments(repository, root: artifacts, otherChat: chat.id, destination: garden)
        try await checkPassageAccess(repository, root: root)
        let other = ProjectRecord(id: "studio", name: "Studio", instructions: "", grants: [], files: [], createdAt: Date(), updatedAt: Date())
        try repository.saveProject(other)
        try "Clean the pump using the purple tool.".write(to: manual, atomically: true, encoding: .utf8)
        _ = try repository.addProjectFile(other.id, from: manual)
        try catalog.set(PassageScope.project(other)[0], enabled: true)
        let studio = Conversation(id: "studio-chat", title: "Equipment", messages: [], updatedAt: Date(), projectID: other.id)
        try repository.saveConversation(studio)
        let separate = try await catalog.find(query, in: studio.id)
        let cross = try catalog.open(initial.sources[0].url, in: studio.id)
        try require(separate?.block.contains("purple tool") == true && separate?.block.contains("March 12") == false && cross == nil,
                    "Identical filenames in different projects stay separate")
        guard let log = initial.sources.first(where: { $0.title.contains("Log.txt") }) else { throw Failure(description: "Missing log") }
        try await checkPassageEdit(repository, project: garden, note: note)
        let old = try catalog.open(log.url, in: chat.id)
        let current = try await catalog.find(query, in: chat.id)
        try require(old == nil && current?.block.contains("April 12") == true && current?.block.contains("March 12") == false,
                    "Changed originals invalidate earlier references")
        let reopened = try LocalChatRepository(url: database, artifactDirectory: artifacts, projectsDirectory: projects)
        let persisted = PassageCatalog(repository: reopened)
        let updated = current!.sources.first(where: { $0.title.contains("Log.txt") })!
        let afterRestart = try persisted.open(updated.url, in: chat.id)
        try require(afterRestart?.passage.contains("April 12") == true, "References survive reopening the database")
        garden.grants = []
        try repository.saveProject(garden)
        let revoked = try persisted.open(updated.url, in: chat.id)
        let remaining = try await persisted.find(query, in: chat.id)
        try require(revoked == nil && remaining?.sources.count == 1 && remaining?.block.contains("April 12") == false,
                    "An open index cannot restore access to a revoked folder")
        try repository.removeProjectFile(garden.id, fileID: added.id)
        let unavailable = try await catalog.find("Search project files for the pump", in: chat.id)
        try require(unavailable?.sources.isEmpty == true && unavailable?.block.contains("No matching") == true,
                    "An explicit request without evidence says so")
        let indexed = try await repository.database.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM passage_files WHERE scope LIKE 'project/garden/%'")
        }
        try require(indexed == 0, "Revocation and removal clear indexed copies immediately")
        print("  Project files and folders OK (authorization, two sources, current versions, restart, removal, revocation and isolation)")
    }
}
