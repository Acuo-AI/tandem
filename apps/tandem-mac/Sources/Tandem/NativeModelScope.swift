import Foundation

struct NativeModelScope: Sendable {
    private enum Role: String { case foreground, worker, document }
    let id: String
    let subject: String
    let assistant: String
    let conversation: String
    let role: String
    let mode: String
    let profile: String
    init(_ value: NativeJSONValue, profile: String) throws {
        try value.requireKeys(["subject", "assistant", "conversation", "role", "mode"])
        subject = try checkedUUID(value.field("subject"))
        assistant = try checkedUUID(value.field("assistant"))
        conversation = try checkedUUID(value.field("conversation"))
        guard let role = value.field("role").stringValue.flatMap(Role.init(rawValue:)), let mode = value.field("mode").stringValue else { throw NativeBrokerError.invalid }
        try nativeCheck(["assistant", "focused"].contains(mode) && (role == .foreground || mode == "assistant"))
        self.role = role.rawValue; self.mode = mode; self.profile = profile
        id = UUID().uuidString.lowercased()
    }
    var binding: String { [subject, assistant, conversation, role, mode, profile].joined(separator: ":") }
    var wire: NativeJSONValue { .object(["scope": .string(id), "subject": .string(subject), "role": .string(role), "mode": .string(mode), "profile": .string(profile), "assistant": .string(assistant), "conversation": .string(conversation)]) }
}
