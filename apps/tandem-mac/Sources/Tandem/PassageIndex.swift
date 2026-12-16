import Foundation
import GRDB
import PDFKit
import Vision
import UniformTypeIdentifiers

extension PassageCatalog {
    struct Part: Sendable {
        let page: Int
        let position: Int
        let body: String
    }

    struct Original: Sendable {
        let file: File
        let location: NativeFolderLocation
        let stamp: String

        func read() throws -> Data {
            try Task.checkCancellation()
            let directory = try NativeFolderIO.parent(of: location)
            let handle = try NativeFolderIO.openFile(directory, location.name, display: file.name)
            defer { try? handle.close() }
            var data = Data()
            while let block = try handle.read(upToCount: NativeFolderIO.chunk), !block.isEmpty {
                try Task.checkCancellation()
                if data.isEmpty && !block.starts(with: "%PDF-".utf8) && NativeFolderTools.isBinary(block)
                    && NativeAttachmentStore.sniff(block) == nil
                    && UTType(filenameExtension: (file.name as NSString).pathExtension)?.conforms(to: .image) != true {
                    throw CocoaError(.fileReadInapplicableStringEncoding)
                }
                data.append(block)
            }
            guard let after = NativeFolderIO.status(directory, location.name), PassageCatalog.stamp(after) == stamp else {
                throw CocoaError(.fileReadUnknown)
            }
            return data
        }
    }

    static func stamp(_ info: stat) -> String {
        "\(info.st_dev):\(info.st_ino):\(info.st_size):\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec):\(info.st_ctimespec.tv_sec):\(info.st_ctimespec.tv_nsec)"
    }

    static func original(_ file: File, folder: FolderGrant) -> Original? {
        guard !file.components.isEmpty, file.components.allSatisfy({
            !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") && !$0.contains("\0")
        }) else { return nil }
        let location = NativeFolderLocation(root: folder, components: file.components)
        guard let parent = try? NativeFolderIO.parent(of: location), let info = NativeFolderIO.status(parent, location.name),
              NativeFolderIO.kind(info) == "file" else { return nil }
        return Original(file: file, location: location, stamp: stamp(info))
    }

    static func files(_ entry: Entry, current: () throws -> Bool) throws -> [File] {
        if let files = entry.files { return files }
        var files: [File] = []
        func visit(_ directory: NativeFolderDescriptor, path: [String]) throws {
            guard try current() else { return }
            for name in try NativeFolderIO.entries(directory) where !name.hasPrefix(".") {
                try Task.checkCancellation()
                guard let info = NativeFolderIO.status(directory, name) else { continue }
                let components = path + [name]
                switch NativeFolderIO.kind(info) {
                case "folder":
                    if let child = try? NativeFolderIO.openDirectory(directory, name, display: name) {
                        try visit(child, path: components)
                    }
                case "file":
                    let key = components.joined(separator: "/")
                    files.append(File(key: key, name: name, components: components))
                default: continue
                }
            }
        }
        guard try current() else { return [] }
        try visit(NativeFolderIO.openRoot(entry.folder), path: [])
        return files
    }

    static func split(_ text: String, page: Int) throws -> [Part] {
        let size = NativeContextAssembler.Caps.filePassages / NativeMemoryRetrievalLimits.itemLimit
        var parts: [Part] = []
        var start = text.startIndex
        var offset = 0
        while start != text.endIndex {
            try Task.checkCancellation()
            var end = text.index(start, offsetBy: size, limitedBy: text.endIndex) ?? text.endIndex
            if end != text.endIndex, let space = text[start..<end].lastIndex(where: \.isWhitespace) {
                end = text.index(after: space)
            }
            let part = text[start..<end]
            if !part.allSatisfy(\.isWhitespace) { parts.append(Part(page: page, position: offset, body: String(part))) }
            offset += part.utf8.count
            start = end
        }
        return parts
    }

    static func recognize(_ data: Data, cpu: Bool) throws -> String {
        let request = VNRecognizeTextRequest()
        if cpu {
            request.recognitionLevel = .fast
            for (stage, devices) in try request.supportedComputeStageDevices {
                for case let .cpu(processor) in devices {
                    request.setComputeDevice(.cpu(processor), for: stage)
                    break
                }
            }
        }
        try VNImageRequestHandler(data: data).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    static func imageText(_ data: Data, read: (Data, Bool) throws -> String = recognize) throws -> String {
        try Task.checkCancellation()
        do { return try read(data, false) }
        catch is CancellationError { throw CancellationError() }
        catch {
            try Task.checkCancellation()
            return try read(data, true)
        }
    }

    static func parts(_ data: Data, name: String) throws -> [Part] {
        if data.starts(with: "%PDF-".utf8) {
            guard let pdf = PDFDocument(data: data), !pdf.isLocked else { return [] }
            return try (0..<pdf.pageCount).flatMap { page in
                try Task.checkCancellation()
                return try split(pdf.page(at: page)?.string ?? "", page: page + 1)
            }
        }
        let ext = (name as NSString).pathExtension
        if UTType(filenameExtension: ext)?.conforms(to: .image) == true || NativeAttachmentStore.sniff(data) != nil {
            return try split(imageText(data), page: 0)
        }
        guard !NativeFolderTools.isBinary(data), let text = String(data: data, encoding: .utf8) else { return [] }
        return try split(text, page: 0)
    }

    func synchronize(_ entry: Entry, chat: String, extract: (Data, String) throws -> [Part] = PassageCatalog.parts) throws {
        let scope = entry.scope
        let versions = try repository.database.read { db in
            let rows = try Row.fetchAll(db, sql: "SELECT id, stamp FROM passage_files WHERE scope = ?", arguments: [scope.id])
            return Dictionary(uniqueKeysWithValues: rows.map { ($0["id"] as String, $0["stamp"] as String) })
        }
        var removed = Set(versions.keys)
        if entry.scope.attachments, entry.through != nil, let allowed = entry.fileIDs { removed.formIntersection(allowed) }
        let files = (try? Self.files(entry) { try live(entry, chat: chat) }) ?? []
        for file in files {
            guard try live(entry, chat: chat, file: file) else { return }
            let id = file.identifier(scope)
            guard let original = Self.original(file, folder: entry.folder) else { continue }
            if versions[id] == original.stamp {
                removed.remove(id)
                continue
            }
            guard let data = try? original.read() else { continue }
            guard try live(entry, chat: chat, file: file) else { return }
            guard let parts = try? extract(data, file.name) else { continue }
            let digest = Self.digest(data)
            let path = String(decoding: try JSONEncoder().encode(file.components), as: UTF8.self)
            guard try live(entry, chat: chat, file: file) else { return }
            try repository.database.write { db in
                guard try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM passage_scopes WHERE id = ?)", arguments: [scope.id]) == true else { return }
                let cached = try Row.fetchAll(db, sql: """
                    SELECT body, vector, embedding FROM passage_parts
                    WHERE file = ? AND vector IS NOT NULL AND embedding IS NOT NULL
                    """, arguments: [id])
                var vectors: [Data: (Data, String)] = [:]
                for row in cached {
                    let body: String = row["body"]
                    vectors[Data(body.utf8)] = (row["vector"], row["embedding"])
                }
                try db.execute(sql: "DELETE FROM passage_files WHERE id = ?", arguments: [id])
                try db.execute(sql: """
                    INSERT INTO passage_files(id, scope, record, title, path, stamp, digest) VALUES (?, ?, ?, ?, ?, ?, ?)
                    """, arguments: [id, scope.id, file.key, file.name, path, original.stamp, digest])
                let insert = try db.makeStatement(sql: "INSERT INTO passage_parts(file, page, position, body, vector, embedding) VALUES (?, ?, ?, ?, ?, ?)")
                for part in parts {
                    try Task.checkCancellation()
                    let cached = vectors[Data(part.body.utf8)]
                    try insert.execute(arguments: [id, part.page, part.position, part.body, cached?.0, cached?.1])
                }
            }
            removed.remove(id)
        }
        try Task.checkCancellation()
        if !removed.isEmpty {
            try repository.database.write { db in
                for id in removed {
                    try db.execute(sql: "DELETE FROM passage_files WHERE id = ? AND stamp = ?", arguments: [id, versions[id]])
                }
            }
        }
    }
}
