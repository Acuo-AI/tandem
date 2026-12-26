import Foundation
import GRDB

protocol NativeRuntimeToolServing: Sendable {
    func revision(scope: NativeModelScope) async throws -> String
    func catalog(scope: NativeModelScope) async throws -> [NativeToolSchema]
    func call(scope: NativeModelScope, id: String, name: String, arguments: NativeJSONValue, expectedRevision: String) async throws -> NativeJSONValue
    func cancel(scope: NativeModelScope) async
}

extension NativeRuntimeToolServing {
    func call(scope: NativeModelScope, id: String, name: String, arguments: NativeJSONValue) async throws -> NativeJSONValue {
        let expected = try await revision(scope: scope)
        return try await call(scope: scope, id: id, name: name, arguments: arguments, expectedRevision: expected)
    }
}

struct NativeRuntimeToolSnapshot: Equatable, Sendable {
    let revision: String?
    let schemas: [NativeToolSchema]
    static func capture(scope: NativeModelScope, authority: (any NativeRuntimeToolServing)?) async throws -> Self {
        guard scope.role != "document", let authority else { return Self(revision: nil, schemas: []) }
        try Task.checkCancellation()
        let before = try await authority.revision(scope: scope)
        try nativeCheck(!before.isEmpty && before.utf8.count <= 1024, .unauthorized)
        let schemas = try await authority.catalog(scope: scope)
        let after = try await authority.revision(scope: scope)
        try Task.checkCancellation()
        try nativeCheck(before == after, .unauthorized)
        try NativeRuntimeTools.validate(schemas)
        return Self(revision: before, schemas: schemas)
    }
}

enum NativeRuntimeTools {
    static let resultBytes = 8_192
    static func validate(_ schemas: [NativeToolSchema]) throws {
        var names = Set<String>()
        for schema in schemas {
            try nativeCheck(schema.name.utf8.count == 44 && schema.name.range(of: #"^mcp_[a-f0-9]{40}$"#, options: .regularExpression) != nil && names.insert(schema.name).inserted)
            try nativeCheck(schema.parameters.field("type") == .string("object"))
            _ = try NativeMCPJSONSchema(schema.parameters)
        }
    }
    static func wire(_ schemas: [NativeToolSchema]) -> NativeJSONValue {
        .array(schemas.map { .object(["name": .string($0.name), "description": .string($0.description), "parameters": $0.parameters]) })
    }
}

extension PiModelLedger {
    func reserveTool(scope: NativeModelScope, id: String, digest: String) throws -> NativeJSONValue? {
        try database.write { db in
            if let row = try Row.fetchOne(db, sql: "SELECT * FROM runtime_tools WHERE subject=? AND id=?", arguments: [scope.subject, id]) {
                let digestValue: DatabaseValue = row["digest"], stateValue: DatabaseValue = row["state"], resultValue: DatabaseValue = row["result"]
                guard case .string(let savedDigest) = digestValue.storage, case .string(let state) = stateValue.storage else { throw NativeBrokerError.storage }
                try nativeCheck(savedDigest == digest, .duplicate)
                try nativeCheck(state == "completed", .uncertain)
                guard case .blob(let data) = resultValue.storage else { throw NativeBrokerError.storage }
                try nativeCheck(data.count <= NativeRuntimeTools.resultBytes, .storage)
                return try NativeJSONValue.readJSON(data)
            }
            let count = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM runtime_tools WHERE subject=?", arguments: [scope.subject]) ?? 0
            try nativeCheck(count < 8, .budget)
            try db.execute(sql: "INSERT INTO runtime_tools VALUES(?,?,?,'reserved',NULL)", arguments: [scope.subject, id, digest])
            return nil
        }
    }
    func settleTool(scope: NativeModelScope, id: String, result: NativeJSONValue) throws {
        try database.write { db in
            try db.execute(sql: "UPDATE runtime_tools SET state='completed',result=? WHERE subject=? AND id=? AND state='reserved'", arguments: [try result.sortedJSONData(), scope.subject, id])
            try nativeCheck(db.changesCount == 1, .uncertain)
        }
    }
    func uncertainTool(scope: NativeModelScope, id: String) {
        try? database.write { db in
            try db.execute(sql: "UPDATE runtime_tools SET state='uncertain',result=NULL WHERE subject=? AND id=? AND state='reserved'", arguments: [scope.subject, id])
        }
    }
}
