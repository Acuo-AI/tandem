import Foundation
import CryptoKit
import CoreFoundation

enum NativeBrokerError: String, Error { case invalid, unauthorized, unavailable, budget, duplicate, uncertain, storage, canceled }

func nativeCheck(_ condition: Bool, _ error: NativeBrokerError = .invalid) throws {
    guard condition else { throw error }
}

extension NativeJSONValue {
    var objectValue: [String: Self]? { if case .object(let value) = self { return value }; return nil }
    var arrayValue: [Self]? { if case .array(let value) = self { return value }; return nil }
    var stringValue: String? { if case .string(let value) = self { return value }; return nil }
    func field(_ key: String) -> Self { objectValue?[key] ?? .null }
    func requireKeys(_ keys: Set<String>, required: Set<String>? = nil) throws {
        try nativeCheck(objectValue != nil && Set(objectValue!.keys).isSubset(of: keys) && (required ?? keys).isSubset(of: Set(objectValue!.keys)))
    }
    func sortedJSONData() throws -> Data {
        try JSONSerialization.data(withJSONObject: any, options: [.sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes])
    }
    static func readJSON(_ data: Data, maximumBytes: Int = 65536) throws -> Self {
        try nativeCheck(data.count <= maximumBytes)
        try NativeTaskJSON.validate(data, maximumBytes: maximumBytes)
        return try decodeJSON(JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]))
    }
    static func decodeJSON(_ value: Any) throws -> Self {
        if let object = value as? [String: Any] { return .object(try object.mapValues(decodeJSON)) }
        if let array = value as? [Any] { return .array(try array.map(decodeJSON)) }
        if let string = value as? String { return .string(string) }
        if let number = value as? NSNumber {
            return CFGetTypeID(number) == CFBooleanGetTypeID() ? .bool(number.boolValue) : .number(number.doubleValue)
        }
        if value is NSNull { return .null }
        throw NativeBrokerError.invalid
    }
}

func checkedUUID(_ value: NativeJSONValue) throws -> String {
    guard let text = value.stringValue, UUID(uuidString: text)?.uuidString.lowercased() == text else { throw NativeBrokerError.invalid }
    return text
}
func checkedToolID(_ value: NativeJSONValue) throws -> String {
    guard let id = value.stringValue, !id.isEmpty, id.utf8.count <= 128,
          id.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { throw NativeBrokerError.invalid }
    return id
}
func nativeSHA256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
