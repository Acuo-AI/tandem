import CryptoKit
import Foundation

public struct SettingsFolders: Sendable {
    public static let current = ".tandem"
    public static let standard = SettingsFolders(fingerprint: [
        0xc7, 0xf6, 0xd3, 0x22, 0xbc, 0x20, 0x5f, 0x26,
        0xde, 0x15, 0x39, 0x99, 0xe8, 0xd9, 0x23, 0xb6,
        0x3b, 0x92, 0x61, 0xce, 0x34, 0xbc, 0xb0, 0xef,
        0x1b, 0x9c, 0x71, 0x1f, 0x84, 0x3e, 0x05, 0xd5
    ], length: 4)

    private let fingerprint: [UInt8]
    private let length: Int

    private init(fingerprint: [UInt8], length: Int) {
        self.fingerprint = fingerprint
        self.length = length
    }

    public init(previousName: String) {
        let name = previousName.lowercased()
        self.init(fingerprint: Self.digest(name), length: name.utf8.count)
    }

    private static func digest(_ name: String) -> [UInt8] {
        Array(SHA256.hash(data: Data(name.utf8)))
    }

    public func matchesPreviousName(_ value: String) -> Bool {
        value.utf8.count == length && Self.digest(value.lowercased()) == fingerprint
    }

    public func matchesPreviousTitle(_ word: String) -> Bool {
        word == word.capitalized && matchesPreviousName(word)
    }

    public func containsPreviousTitle(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        guard length > 0, bytes.count >= length else { return false }
        return (0...(bytes.count - length)).contains { index in
            (65...90).contains(bytes[index]) && matchesPreviousTitle(String(decoding: bytes[index..<(index + length)], as: UTF8.self))
        }
    }

    public func containsPreviousName(_ text: String) -> Bool {
        let bytes = Array(text.lowercased().utf8)
        guard length > 0, bytes.count >= length else { return false }
        return (0...(bytes.count - length)).contains { index in
            let part = bytes[index..<(index + length)]
            return part.allSatisfy { (97...122).contains($0) } && matchesPreviousName(String(decoding: part, as: UTF8.self))
        }
    }

    public func referencesPreviousFolder(_ command: String) -> Bool {
        command.components(separatedBy: "/.").dropFirst().contains {
            matchesPreviousName(String($0.prefix(length)))
        }
    }

    public func roots(home: URL, considering candidate: URL? = nil) throws -> [URL] {
        let current = home.appendingPathComponent(Self.current, isDirectory: true)
        func matches(_ entry: String) -> Bool {
            entry.hasPrefix(".") && entry.utf8.count == length + 1 && matchesPreviousName(String(entry.dropFirst()))
        }
        func including(_ folder: String) -> [URL] {
            [current, home.appendingPathComponent(folder.lowercased(), isDirectory: true)]
        }
        if let supplied = candidate?.standardizedFileURL.pathComponents.first(where: matches) {
            return including(supplied)
        }
        do {
            let entries = try FileManager.default.contentsOfDirectory(atPath: home.path)
            return entries.first(where: matches).map(including) ?? [current]
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return [current]
        }
    }
}
