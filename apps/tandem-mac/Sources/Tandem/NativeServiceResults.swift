import Foundation

enum NativeServiceResults {
    static func fitting(_ history: [NativeChatMessage], activities: [NativeToolActivity],
                        measure: ([NativeChatMessage]) -> NativeChatBudget) -> [NativeChatMessage] {
        guard measure(history).over else { return history }
        let projected = compact(history, activities: activities)
        return NativeToolResultBudget.fitted(projected, budget: measure(projected))
    }

    static func receiving(_ value: NativeJSONValue, definition: NativeToolDefinition, budget: Int) throws -> (saved: String, prompt: String?) {
        if definition.readingSource != nil, definition.effect == .read, definition.resultByteBudget == nil,
           !NativeToolLoop.resultFailed(value, toolName: definition.name) {
            let full = try NativeToolLoop.serializedResult(value)
            if full.utf8.count <= budget { return (full, nil) }
            if let copy = singleCopy(full), copy.utf8.count <= budget { return (full, copy) }
        }
        return (try NativeToolResultBudget.serialized(value, maximumBytes: budget, tool: definition.name), nil)
    }

    static func singleCopy(_ original: String) -> String? {
        let bytes = Data(original.utf8)
        guard (try? NativeTaskJSON.validate(bytes, maximumBytes: NativeMCPSDKConnection.responseBytes)) != nil,
              var root = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any],
              root["truncated"] == nil, root["error"] == nil,
              var result = root["content"] as? [String: Any], result["isError"] as? Bool != true,
              let record = result["structuredContent"] as? [String: Any],
              let structured = try? JSONSerialization.data(withJSONObject: record, options: .sortedKeys),
              let blocks = result["content"] as? [[String: Any]] else { return nil }
        let retained = blocks.filter { item in
            guard item.count == 2, item["type"] as? String == "text", let text = item["text"] as? String else { return true }
            let data = Data(text.utf8)
            guard (try? NativeTaskJSON.validate(data, maximumBytes: NativeMCPSDKConnection.responseBytes)) != nil,
                  let value = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let comparison = try? JSONSerialization.data(withJSONObject: value, options: .sortedKeys) else { return true }
            return comparison != structured
        }
        guard retained.count < blocks.count else { return nil }
        result["content"] = retained
        root["content"] = result
        guard let data = try? JSONSerialization.data(withJSONObject: root, options: [.sortedKeys, .withoutEscapingSlashes]),
              data.count < bytes.count else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func compact(_ messages: [NativeChatMessage], activities: [NativeToolActivity]) -> [NativeChatMessage] {
        let reads = activities.filter { $0.reads == true && $0.state == .succeeded && NativeMCPServerConfiguration.isServiceTool($0.toolID) }
        guard !reads.isEmpty else { return messages }
        return messages.map { message in
            guard message.role == "tool", let id = message.toolCallID,
                  let result = reads.first(where: { $0.id == id })?.result, result.utf8.elementsEqual(message.content.utf8),
                  let content = singleCopy(result) else { return message }
            return NativeChatMessage(role: message.role, content: content, toolCallID: id,
                                     toolCalls: message.toolCalls, images: message.images, historyID: message.historyID)
        }
    }

    static func compact(_ messages: [NativeTaskGenerationMessage], reads: Set<String>) -> [NativeTaskGenerationMessage] {
        guard !reads.isEmpty else { return messages }
        var pending = Set<String>()
        return messages.map { message in
            if message.role == "assistant" {
                pending = Set((message.toolCalls ?? []).filter { reads.contains($0.name) }.map(\.id))
            }
            guard message.role == "tool", let id = message.toolCallID, pending.remove(id) != nil,
                  let content = singleCopy(message.content) else { return message }
            return NativeTaskGenerationMessage(role: message.role, content: content, toolCalls: message.toolCalls, toolCallID: id)
        }
    }
}
