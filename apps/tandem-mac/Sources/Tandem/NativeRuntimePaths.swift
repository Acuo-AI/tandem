import Foundation

struct NativeRuntimePaths {
    let node: URL
    let repository: URL
    let python: URL?

    private struct Entry: Decodable {
        let path: String
        let sha256: String?
        let link: String?
    }
    private struct Manifest: Decodable {
        let schema: Int
        let platform: String
        let python: String?
        let node: String
        let repo: String
        let files: [Entry]
    }

    static func resolve() throws -> Self {
        #if TANDEM_PACKAGED_RUNTIME
        return try packaged()
        #else
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        return try source(root: root, searchPath: ProcessInfo.processInfo.environment["PATH"] ?? "")
        #endif
    }

    static func source(root: URL, searchPath: String) throws -> Self {
        for directory in searchPath.split(separator: ":", omittingEmptySubsequences: true) {
            guard directory.hasPrefix("/") else { continue }
            let node = URL(fileURLWithPath: String(directory)).appendingPathComponent("node").resolvingSymlinksInPath()
            if executable(node) { return Self(node: node, repository: root, python: nil) }
        }
        throw NativeBrokerError.unavailable
    }

    private static func executable(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true && FileManager.default.isExecutableFile(atPath: url.path)
    }

    static func packaged(resources: URL? = Bundle.main.resourceURL) throws -> Self {
        #if TANDEM_PACKAGED_RUNTIME
        guard let resources else { throw NativeBrokerError.unavailable }
        return try verified(resources: resources, seal: TandemPackagedRuntimeSeal.sha256)
        #else
        throw NativeBrokerError.unavailable
        #endif
    }

    static func verified(resources: URL, seal: String) throws -> Self {
        let root = resources.appendingPathComponent("TandemRuntime", isDirectory: true).standardizedFileURL
        try nativeCheck(root == root.resolvingSymlinksInPath(), .unavailable)
        let manifestURL = root.appendingPathComponent("manifest.json")
        try nativeCheck(manifestURL == manifestURL.resolvingSymlinksInPath(), .unavailable)
        let data = try Data(contentsOf: manifestURL)
        try nativeCheck(data.count <= 16 * 1024 * 1024)
        try nativeCheck(nativeSHA256(data) == seal, .unavailable)
        let manifest = try JSONDecoder().decode(Manifest.self, from: data)
        try nativeCheck(manifest.schema == 1 && manifest.platform == "macos-arm64" && (manifest.python == nil || manifest.python == "python/bin/python3") && manifest.node == "node/bin/node" && manifest.repo == "repo")
        var expected = Set<String>()
        for entry in manifest.files {
            try nativeCheck(!entry.path.isEmpty && !entry.path.hasPrefix("/") && !entry.path.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0 == ".." || $0 == "." || $0.isEmpty }))
            try nativeCheck(expected.insert(entry.path).inserted)
            let url = root.appendingPathComponent(entry.path)
            let resolved = url.resolvingSymlinksInPath()
            try nativeCheck(resolved.path.hasPrefix(root.path + "/"), .unavailable)
            let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
            if let link = entry.link {
                try nativeCheck(entry.sha256 == nil && values.isSymbolicLink == true && !link.hasPrefix("/"))
                try nativeCheck(try FileManager.default.destinationOfSymbolicLink(atPath: url.path) == link)
            } else {
                try nativeCheck(values.isSymbolicLink != true && values.isRegularFile == true && entry.sha256?.count == 64)
                try nativeCheck(nativeSHA256(try Data(contentsOf: url, options: .mappedIfSafe)) == entry.sha256, .unavailable)
            }
        }
        try nativeCheck(try inventory(root) == expected.union(["manifest.json"]), .unavailable)
        let node = root.appendingPathComponent(manifest.node)
        let repository = root.appendingPathComponent(manifest.repo, isDirectory: true)
        let python = manifest.python.map { root.appendingPathComponent($0) }
        try nativeCheck(expected.contains(manifest.node) && executable(node), .unavailable)
        try nativeCheck(try repository.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true, .unavailable)
        if let python { try nativeCheck(executable(python), .unavailable) }
        return Self(node: node, repository: repository, python: python)
    }

    static func inventory(_ root: URL) throws -> Set<String> {
        let root = root.standardizedFileURL
        let prefix = root.path + "/"
        var actual = Set<String>()
        guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { throw NativeBrokerError.unavailable }
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values.isDirectory != true || values.isSymbolicLink == true {
                let path = url.standardizedFileURL.path
                try nativeCheck(path.hasPrefix(prefix), .unavailable)
                actual.insert(String(path.dropFirst(prefix.count)))
            }
        }
        return actual
    }
}
