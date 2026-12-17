import CryptoKit
import Darwin
import Foundation
import Security

enum ChromeHost {
    static let identifier = "app.tandem.browser"
    static var source: URL? {
        TandemResources.bundle?.resourceURL?.appendingPathComponent("Chrome", isDirectory: true).resolvingSymlinksInPath()
    }

    static var extensionOrigin: String? {
        guard let source else { return nil }
        let hash = SHA256.hash(data: Data(source.path.utf8)).prefix(16)
        let id = hash.flatMap { [97 + ($0 >> 4), 97 + ($0 & 15)] }
        return "chrome-extension://" + String(decoding: id, as: UTF8.self) + "/"
    }

    static func setup() throws -> URL {
        guard let folder = AppLocations.chromeMessagingDirectory, let binary = Bundle.main.executableURL,
            let source, let extensionOrigin,
            FileManager.default.fileExists(atPath: source.appendingPathComponent("manifest.json").path)
        else {
            throw PrivateSiteError.unavailable
        }
        let manager = FileManager.default
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(identifier + ".json")
        let manifest: [String: Any] = [
            "name": identifier, "description": "Tandem", "path": binary.path,
            "type": "stdio", "allowed_origins": [extensionOrigin],
        ]
        let data = try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
        try data.write(to: file, options: .atomic)
        return source
    }

    static var path: String {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let length = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
        guard length > 1 && length <= buffer.count else { return "" }
        return String(decoding: buffer.prefix(length - 1).map { UInt8(bitPattern: $0) }, as: UTF8.self) + identifier + ".sock"
    }

    static func socketAt(_ path: String, listening: Bool) throws -> FileHandle {
        var local = sockaddr_un()
        let bytes = path.utf8CString
        guard !path.isEmpty, bytes.count <= MemoryLayout.size(ofValue: local.sun_path) else { throw PrivateSiteError.closed }
        local.sun_family = sa_family_t(AF_UNIX)
        local.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &local.sun_path) { storage in
            storage.copyBytes(from: bytes.map { UInt8(bitPattern: $0) })
        }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw PrivateSiteError.closed }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        let size = socklen_t(local.sun_len)
        let status = withUnsafePointer(to: &local) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                listening ? Darwin.bind(descriptor, $0, size) : Darwin.connect(descriptor, $0, size)
            }
        }
        guard status == 0 else { throw PrivateSiteError.closed }
        var yes: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout.size(ofValue: yes)))
        var timeout = timeval(tv_sec: 25, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout)))
        return handle
    }

    static func verify(_ peer: Int32) throws {
        var token = audit_token_t()
        var count = socklen_t(MemoryLayout.size(ofValue: token))
        var own: SecCode?
        var remote: SecCode?
        guard getsockopt(peer, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &count) == 0, token.val.1 == geteuid(),
            SecCodeCopySelf([], &own) == errSecSuccess, let own,
            let identity = signingHash(own)
        else { throw PrivateSiteError.closed }
        let attributes = [kSecGuestAttributeAudit as String: withUnsafeBytes(of: token) { Data($0) }]
        guard SecCodeCopyGuestWithAttributes(nil, attributes as CFDictionary, [], &remote) == errSecSuccess, let remote,
            SecCodeCheckValidity(remote, [], nil) == errSecSuccess, signingHash(remote) == identity
        else {
            throw PrivateSiteError.closed
        }
    }

    private static func signingHash(_ code: SecCode) -> Data? {
        var fixed: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopyStaticCode(code, [], &fixed) == errSecSuccess, let fixed,
            SecCodeCopySigningInformation(fixed, [], &info) == errSecSuccess
        else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data
    }

    static func isChrome(_ pid: pid_t) -> Bool {
        var code: SecCode?
        var rule: SecRequirement?
        let signature = #"identifier "com.google.Chrome" and anchor apple generic and certificate leaf[subject.OU] = EQHXZ8M8AV"#
        let attributes = [kSecGuestAttributePid as String: pid]
        return SecCodeCopyGuestWithAttributes(nil, attributes as CFDictionary, [], &code) == errSecSuccess
            && SecRequirementCreateWithString(signature as CFString, [], &rule) == errSecSuccess
            && code.map { code in rule.map { SecCodeCheckValidity(code, [], $0) == errSecSuccess } ?? false } == true
    }

    static let bundleID = "com.google.Chrome"

    private static var lockPath: String {
        if let root = AppLocations.headlessRoot { return root.appendingPathComponent(identifier + ".lock").path }
        let location = path
        return location.isEmpty ? "" : location + ".lock"
    }

    static var captureGeneration: UInt64? {
        let file = lockPath
        guard !file.isEmpty else { return nil }
        let descriptor = open(file, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_SHLOCK)
        guard descriptor >= 0 else { return errno == ENOENT ? 0 : nil }
        defer { close(descriptor) }
        var generation: UInt64 = 0
        let size = pread(descriptor, &generation, MemoryLayout<UInt64>.size, 0)
        return size == 0 || size == MemoryLayout<UInt64>.size ? generation : nil
    }

    static func reserveTab() throws -> FileHandle {
        let descriptor = open(lockPath, O_CREAT | O_RDWR | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard descriptor >= 0 else { throw PrivateSiteError.closed }
        let lock = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var generation = UInt64.random(in: 1...UInt64.max)
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0,
            pwrite(descriptor, &generation, MemoryLayout<UInt64>.size, 0) == MemoryLayout<UInt64>.size
        else { throw PrivateSiteError.closed }
        return lock
    }

    static func relay() throws {
        guard isChrome(getppid()) else { throw PrivateSiteError.closed }
        let location = path
        guard !location.isEmpty else { throw PrivateSiteError.closed }
        let lock = try reserveTab()
        defer { try? lock.close() }
        unlink(location)
        let listener = try socketAt(location, listening: true)
        defer {
            unlink(location)
            try? listener.close()
        }
        guard chmod(location, 0o600) == 0, listen(listener.fileDescriptor, 1) == 0 else { throw PrivateSiteError.closed }
        var handles = [
            pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0),
            pollfd(fd: listener.fileDescriptor, events: Int16(POLLIN), revents: 0),
        ]
        var client: FileHandle?
        while poll(&handles, 2, -1) > 0 {
            if handles[0].revents != 0 {
                guard let client else { return }
                try write(read(.standardInput), to: client)
            }
            if handles[1].revents != 0 {
                if let client {
                    try write(read(client), to: .standardOutput)
                } else {
                    let peer = accept(listener.fileDescriptor, nil, nil)
                    guard peer >= 0 else { return }
                    client = FileHandle(fileDescriptor: peer, closeOnDealloc: true)
                    try verify(peer)
                    handles[1].fd = peer
                }
            }
        }
    }

    static func read(_ file: FileHandle) throws -> Data {
        func exact(_ count: Int) throws -> Data {
            var data = Data()
            while data.count < count {
                guard let part = try file.read(upToCount: count - data.count), !part.isEmpty else { throw PrivateSiteError.closed }
                data.append(part)
            }
            return data
        }
        let count = try exact(4).withUnsafeBytes { Int($0.loadUnaligned(as: UInt32.self).littleEndian) }
        guard count > 0, count <= 1024 * 1024 else { throw PrivateSiteError.closed }
        return try exact(count)
    }

    static func write(_ data: Data, to file: FileHandle) throws {
        guard !data.isEmpty, data.count <= 1024 * 1024 else { throw PrivateSiteError.closed }
        var packet = withUnsafeBytes(of: UInt32(data.count).littleEndian) { Data($0) }
        packet.append(data)
        try file.write(contentsOf: packet)
    }
}
