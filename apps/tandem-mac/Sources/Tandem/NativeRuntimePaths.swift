import Foundation
import CryptoKit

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
        let directory = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw NativeBrokerError.unavailable }
        defer { close(directory) }
        var expected = Set<String>()
        let prefix = root.path + "/"
        for entry in manifest.files {
            try nativeCheck(!entry.path.isEmpty && !entry.path.hasPrefix("/") && !entry.path.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0 == ".." || $0 == "." || $0.isEmpty }))
            try nativeCheck(expected.insert(entry.path).inserted)
            if let link = entry.link {
                let path = prefix + entry.path
                try nativeCheck(entry.sha256 == nil && !link.hasPrefix("/"))
                try nativeCheck(try FileManager.default.destinationOfSymbolicLink(atPath: path) == link)
                try nativeCheck(URL(fileURLWithPath: path).resolvingSymlinksInPath().path.hasPrefix(prefix), .unavailable)
            } else {
                guard let digest = entry.sha256, digest.utf8.count == 64 else { throw NativeBrokerError.invalid }
                try verifyFile(entry.path, in: directory, digest: digest)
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

    private static let digits = Array("0123456789abcdef".utf8)

    private static func verifyFile(_ path: String, in directory: Int32, digest: String) throws {
        let fd = openat(directory, path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw NativeBrokerError.unavailable }
        defer { close(fd) }
        var info = stat()
        try nativeCheck(fstat(fd, &info) == 0 && info.st_mode & S_IFMT == S_IFREG, .unavailable)
        let size = Int(info.st_size)
        let data: Data
        if size > 0 {
            guard let buffer = mmap(nil, size, PROT_READ, MAP_PRIVATE, fd, 0), buffer != MAP_FAILED else { throw NativeBrokerError.unavailable }
            data = Data(bytesNoCopy: buffer, count: size, deallocator: .unmap)
        } else {
            data = Data()
        }
        var bytes = digest.utf8.makeIterator()
        for value in SHA256.hash(data: data) {
            try nativeCheck(bytes.next() == digits[Int(value >> 4)] && bytes.next() == digits[Int(value & 15)], .unavailable)
        }
    }

    static func inventory(_ root: URL) throws -> Set<String> {
        var actual = Set<String>()
        let prefix = root.standardizedFileURL.path + "/"
        var directories = [""]
        while let folder = directories.popLast() {
            let directory = prefix + folder
            for name in try FileManager.default.contentsOfDirectory(atPath: directory) {
                var info = stat()
                try nativeCheck(lstat(directory + name, &info) == 0, .unavailable)
                if info.st_mode & S_IFMT == S_IFDIR {
                    directories.append(folder + name + "/")
                } else {
                    try nativeCheck(actual.insert(folder + name).inserted, .unavailable)
                }
            }
        }
        return actual
    }
}
