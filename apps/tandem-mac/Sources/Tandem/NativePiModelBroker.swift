import Foundation
import GRDB
import Darwin

func piCanonical(_ url: URL) throws -> URL {
    if let resolved = realpath(url.path, nil) {
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved))
    }
    try nativeCheck(errno == ENOENT && url.path != "/", .storage)
    return try piCanonical(url.deletingLastPathComponent()).appendingPathComponent(url.lastPathComponent)
}

final class PiExperimentRoot: @unchecked Sendable {
    let url: URL
    private var lock: Int32 = -1
    init(_ url: URL) throws {
        AppLocations.refuseRealData(url)
        var original = stat()
        if lstat(url.path, &original) == 0 { try nativeCheck((original.st_mode & S_IFMT) == S_IFDIR, .storage) }
        let path = try piCanonical(url)
        let standards = try AppLocations.protectedConfigFolders(home: FileManager.default.homeDirectoryForCurrentUser, considering: path).map(piCanonical)
        var resolvedAssistant: URL?
        if AppLocations.settingInEffect { resolvedAssistant = try piCanonical(AppLocations.current.assistant) }
        try nativeCheck(standards.allSatisfy { Self.allowsLocation(path, standardConfig: $0, resolvedAssistant: resolvedAssistant) }, .storage)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var info = stat()
        try nativeCheck(lstat(path.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR && info.st_uid == getuid() && info.st_mode & 0o077 == 0, .storage)
        for name in ["broker.lock", "broker.sqlite", "broker.sqlite-wal", "broker.sqlite-shm", "broker.sqlite-journal"] {
            let file = path.appendingPathComponent(name)
            if lstat(file.path, &info) == 0 { try nativeCheck((info.st_mode & S_IFMT) == S_IFREG && info.st_uid == getuid() && info.st_nlink == 1 && info.st_mode & 0o077 == 0, .storage) }
            else { try nativeCheck(errno == ENOENT, .storage) }
        }
        lock = open(path.appendingPathComponent("broker.lock").path, O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
        guard lock >= 0 && flock(lock, LOCK_EX | LOCK_NB) == 0 else { if lock >= 0 { close(lock) }; lock = -1; throw NativeBrokerError.storage }
        self.url = path
    }
    deinit { if lock >= 0 { close(lock) } }

    static func allowsLocation(_ path: URL, standardConfig: URL, resolvedAssistant: URL?) -> Bool {
        let isRoot = path.path == "/"
        let isStandardConfig = AppLocations.namesSameFolder(path, standardConfig)
        let holdsStandardConfig = AppLocations.isInside(standardConfig, path, includingFolder: false)
        let underStandardConfig = AppLocations.isInside(path, standardConfig, includingFolder: false)
        let isResolvedAssistant = resolvedAssistant.map { AppLocations.isInside(path, $0, includingFolder: true) } ?? false
        let assistantDeepEnough = resolvedAssistant.map { candidate in
            !AppLocations.namesSameFolder(candidate.deletingLastPathComponent(), standardConfig)
        } ?? false
        let handedOut = isResolvedAssistant && assistantDeepEnough
        guard !isRoot, !isStandardConfig, !holdsStandardConfig else { return false }
        return !underStandardConfig || handedOut
    }
}

final class PiModelLedger: @unchecked Sendable {
    let owner: PiExperimentRoot
    let database: DatabaseQueue
    let profile: String
    let budget: Int64
    let baseline: Int64
    let requestLimit: Int
    var reservation: Int64 { requestLimit > 12 ? 10_000_000 : 1_000_000 }
    init(root: URL, manifest: String, budget: Int64 = 1_000_000_000, baseline: Int64 = 0, ownerBinding: String = "fixture", transport: PiTransportKind = .mock, requestLimit: Int = 12) throws {
        try nativeCheck((12...1000).contains(requestLimit))
        self.requestLimit = requestLimit
        try nativeCheck(budget > 0 && budget <= 200_000_000_000 && baseline >= 0 && baseline <= budget, .budget)
        owner = try PiExperimentRoot(root)
        self.budget = budget
        self.baseline = baseline
        let file = owner.url.appendingPathComponent("broker.sqlite")
        let fd = open(file.path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        try nativeCheck(fd >= 0, .storage)
        close(fd)
        var configuration = Configuration()
        configuration.busyMode = .timeout(0.25)
        configuration.prepareDatabase { db in try db.execute(sql: "PRAGMA synchronous=FULL") }
        database = try DatabaseQueue(path: file.path, configuration: configuration)
        profile = try database.write { db in
            try db.execute(sql: "CREATE TABLE IF NOT EXISTS metadata(key TEXT PRIMARY KEY,value TEXT NOT NULL)")
            try db.execute(sql: "CREATE TABLE IF NOT EXISTS bindings(subject TEXT PRIMARY KEY,binding TEXT NOT NULL)")
            try db.execute(sql: "CREATE TABLE IF NOT EXISTS requests(id TEXT PRIMARY KEY,subject TEXT NOT NULL,digest TEXT NOT NULL,status TEXT NOT NULL,reserved INTEGER NOT NULL,charged INTEGER,reply BLOB)")
            for (key, value) in [("manifest", manifest), ("transport", transport.rawValue), ("budget", String(budget)), ("baseline", String(baseline)), ("owner_binding", ownerBinding)] {
                try db.execute(sql: "INSERT OR IGNORE INTO metadata VALUES(?,?)", arguments: [key, value])
                try nativeCheck(try Self.storedString(db, sql: "SELECT value FROM metadata WHERE key=?", arguments: [key]) == value, .unauthorized)
            }
            let generated = UUID().uuidString.lowercased()
            try db.execute(sql: "INSERT OR IGNORE INTO metadata VALUES('profile',?)", arguments: [generated])
            guard let profile = try Self.storedString(db, sql: "SELECT value FROM metadata WHERE key='profile'") else { throw NativeBrokerError.storage }
            _ = try checkedUUID(.string(profile))
            try db.execute(sql: "CREATE TABLE IF NOT EXISTS runtime_tools(subject TEXT NOT NULL,id TEXT NOT NULL,digest TEXT NOT NULL,state TEXT NOT NULL,result BLOB,PRIMARY KEY(subject,id))")
            try db.execute(sql: "UPDATE runtime_tools SET state='uncertain' WHERE state='reserved'")
            try db.execute(sql: "UPDATE requests SET status='uncertain' WHERE status='reserved'")
            try Self.validateRows(db, budget: budget - baseline, requestLimit: requestLimit)
            return profile
        }
    }
    static func storedString(_ db: Database, sql: String, arguments: StatementArguments = []) throws -> String? {
        guard let row = try Row.fetchOne(db, sql: sql, arguments: arguments) else { return nil }
        let value: DatabaseValue = row[0]
        guard case .string(let result) = value.storage else { throw NativeBrokerError.storage }
        return result
    }
    static func validateRows(_ db: Database, budget: Int64, requestLimit: Int = 12) throws {
        let rows = try Row.fetchAll(db, sql: "SELECT * FROM requests")
        try nativeCheck(rows.count <= requestLimit, .storage)
        var exposure: Int64 = 0, counts: [String: Int] = [:]
        for row in rows {
            let idValue: DatabaseValue = row["id"], subjectValue: DatabaseValue = row["subject"], digestValue: DatabaseValue = row["digest"], statusValue: DatabaseValue = row["status"]
            let reservedValue: DatabaseValue = row["reserved"], chargedValue: DatabaseValue = row["charged"], replyValue: DatabaseValue = row["reply"]
            guard case .string(let id) = idValue.storage, case .string(let subject) = subjectValue.storage, case .string(let digest) = digestValue.storage, case .string(let status) = statusValue.storage, case .int64(let reserved) = reservedValue.storage else { throw NativeBrokerError.storage }
            _ = try checkedUUID(.string(id)); _ = try checkedUUID(.string(subject))
            let charged: Int64?, reply: Data?
            switch chargedValue.storage { case .null: charged = nil; case .int64(let value): charged = value; default: throw NativeBrokerError.storage }
            switch replyValue.storage { case .null: reply = nil; case .blob(let value): reply = value; default: throw NativeBrokerError.storage }
            try nativeCheck(digest.count == 64 && digest.allSatisfy { "0123456789abcdef".contains($0) } && ["reserved", "completed", "uncertain", "abandoned", "not_sent", "rejected"].contains(status) && reserved == (requestLimit > 12 ? 10_000_000 : 1_000_000), .storage)
            if status == "completed" {
                try nativeCheck(charged != nil && reply != nil, .storage)
                let saved = try NativeJSONValue.readJSON(reply!)
                try PiModelReply.validate(saved)
                try nativeCheck(charged == PiModelReply.costNanos(saved) && charged! <= reserved, .storage)
            } else if status == "not_sent" || status == "rejected" { try nativeCheck(charged == 0 && reply == nil, .storage) }
            else { try nativeCheck(charged == nil && reply == nil, .storage) }
            let document = try isDocument(db, subject: subject)
            try nativeCheck(status != "abandoned" || document, .storage)
            if let reply {
                let output = try NativeJSONValue.readJSON(reply).field("usage").field("output")
                guard case .number(let count) = output else { throw NativeBrokerError.storage }
                try nativeCheck(count <= (document ? 1024 : 256), .storage)
            }
            counts[subject, default: 0] += 1
            try nativeCheck(counts[subject]! <= (document ? 12 : 4), .storage)
            exposure += charged ?? reserved
        }
        try nativeCheck(exposure <= budget, .storage)
    }
    static func isDocument(_ db: Database, subject: String) throws -> Bool {
        let binding = try storedString(db, sql: "SELECT binding FROM bindings WHERE subject=?", arguments: [subject])
        let parts = binding?.split(separator: ":") ?? []
        return parts.count == 6 && parts[3] == "document" && parts[4] == "assistant"
    }
    static func unresolved(_ db: Database, subject: String? = nil) throws -> Bool {
        for row in try Row.fetchAll(db, sql: "SELECT subject FROM requests WHERE status='uncertain'") {
            let owner: String = row["subject"]
            let document = try isDocument(db, subject: owner)
            if owner == subject || !document { return true }
        }
        return false
    }
    func hasUncertainty() throws -> Bool { try database.read { try Self.unresolved($0) } }
    func retryDocument(_ subject: String) throws {
        try database.write { db in
            let count = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM requests WHERE subject=?", arguments: [subject]) ?? 0
            if count == 0 { return }
            try nativeCheck(try Self.isDocument(db, subject: subject), .unauthorized)
            try db.execute(sql: "UPDATE requests SET status='abandoned' WHERE subject=? AND status='uncertain'", arguments: [subject])
            try Self.validateRows(db, budget: budget - baseline, requestLimit: requestLimit)
        }
    }
    func bind(_ scope: NativeModelScope) throws {
        try database.write { db in
            try db.execute(sql: "INSERT OR IGNORE INTO bindings VALUES(?,?)", arguments: [scope.subject, scope.binding])
            try nativeCheck(try Self.storedString(db, sql: "SELECT binding FROM bindings WHERE subject=?", arguments: [scope.subject]) == scope.binding, .unauthorized)
        }
    }
    func reserve(_ request: PiModelRequest) throws -> NativeJSONValue? {
        try database.write { db in
            try Self.validateRows(db, budget: budget - baseline, requestLimit: requestLimit)
            if let row = try Row.fetchOne(db, sql: "SELECT digest,status,reply FROM requests WHERE id=?", arguments: [request.id]) {
                try nativeCheck(row["digest"] as String == request.digest, .duplicate)
                if row["status"] as String == "rejected" {
                    try nativeCheck(try !Self.unresolved(db, subject: request.scope.subject), .uncertain)
                    let exposure = try Int64.fetchOne(db, sql: "SELECT COALESCE(SUM(COALESCE(charged,reserved)),0) FROM requests") ?? budget
                    try nativeCheck(exposure <= budget - baseline - reservation, .budget)
                    try db.execute(sql: "UPDATE requests SET status='reserved',charged=NULL WHERE id=? AND status='rejected'", arguments: [request.id])
                    return nil
                }
                guard row["status"] as String == "completed", let data: Data = row["reply"] else { throw NativeBrokerError.uncertain }
                return try NativeJSONValue.readJSON(data)
            }
            try nativeCheck(try !Self.unresolved(db, subject: request.scope.subject), .uncertain)
            let count = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM requests") ?? 12
            let own = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM requests WHERE subject=?", arguments: [request.scope.subject]) ?? 4
            let exposure = try Int64.fetchOne(db, sql: "SELECT COALESCE(SUM(COALESCE(charged,reserved)),0) FROM requests") ?? budget
            try nativeCheck(count < requestLimit && own < (request.scope.role == "document" ? 12 : 4) && exposure <= budget - baseline - reservation, .budget)
            try db.execute(sql: "INSERT INTO requests VALUES(?,?,?,'reserved',?,NULL,NULL)", arguments: [request.id, request.scope.subject, request.digest, reservation])
            return nil
        }
    }
    func settle(_ id: String, reply: NativeJSONValue) throws {
        let data = try reply.sortedJSONData()
        try PiModelReply.validate(reply)
        let charged = PiModelReply.costNanos(reply)
        try nativeCheck(charged >= 0 && charged <= reservation, .budget)
        try database.write { db in
            try db.execute(sql: "UPDATE requests SET status='completed',charged=?,reply=? WHERE id=? AND status='reserved'", arguments: [charged, data, id])
            try nativeCheck(db.changesCount == 1, .storage)
        }
    }
    func notSent(_ id: String) throws {
        try database.write { db in
            try db.execute(sql: "UPDATE requests SET status='not_sent',charged=0 WHERE id=? AND status='reserved'", arguments: [id])
            try nativeCheck(db.changesCount == 1, .storage)
        }
    }
    func reject(_ id: String) {
        try? database.write { db in try db.execute(sql: "UPDATE requests SET status='rejected',charged=0 WHERE id=? AND status='reserved'", arguments: [id]) }
    }
    func uncertain(_ id: String) {
        try? database.write { db in try db.execute(sql: "UPDATE requests SET status='uncertain' WHERE id=? AND status='reserved'", arguments: [id]) }
    }
    func snapshot() throws -> NativeJSONValue {
        try database.read { db in
            try Self.validateRows(db, budget: budget - baseline, requestLimit: requestLimit)
            let rows = try Row.fetchAll(db, sql: "SELECT id,status,reserved,charged FROM requests ORDER BY rowid")
            return .array(rows.map { row in .object(["id": .string(row["id"]), "status": .string(row["status"]), "reserved": .number(Double(row["reserved"] as Int64)), "charged": (row["charged"] as Int64?).map { .number(Double($0)) } ?? .null]) })
        }
    }
}

struct PiNoSpendRejection: Error {
    let error: Error
}

enum PiModelReply {
    static func costNanos(_ reply: NativeJSONValue) -> Int64 {
        guard case .number(let cost) = reply.field("usage").field("cost_usd"), cost.isFinite, cost >= 0, cost <= 0.01 else { return -1 }
        return Int64((cost * 1_000_000_000).rounded(.up))
    }
    static func validate(_ reply: NativeJSONValue, request: PiModelRequest? = nil) throws {
        try reply.requireKeys(["content", "usage"])
        try reply.field("usage").requireKeys(["input", "output", "cost_usd"])
        guard case .number(let input) = reply.field("usage").field("input"), case .number(let output) = reply.field("usage").field("output") else { throw NativeBrokerError.invalid }
        try nativeCheck(input.isFinite && input.rounded() == input && (0...16384).contains(input) && output.isFinite && output.rounded() == output && (0...(request == nil || request?.scope.role == "document" ? 1024 : 256)).contains(output) && costNanos(reply) >= 0 && (try reply.sortedJSONData()).count <= 65536)
        guard let content = reply.field("content").arrayValue, !content.isEmpty, content.count <= 9 else { throw NativeBrokerError.invalid }
        var ids = Set<String>()
        for block in content {
            if block.field("type").stringValue == "text" { try PiModelRequest.text(block) }
            else {
                try block.requireKeys(["type", "id", "name", "arguments"])
                try nativeCheck(block.field("type").stringValue == "toolCall")
                let id = try checkedToolID(block.field("id"))
                try nativeCheck(ids.insert(id).inserted && ids.count <= 8)
                if let request {
                    try nativeCheck(request.toolCount + ids.count <= 8 && !request.toolIDs.contains(id))
                    try PiModelRequest.arguments(block.field("arguments"), name: block.field("name").stringValue ?? "", scope: request.scope, hostTools: request.hostTools)
                } else {
                    try nativeCheck(block.field("name").stringValue != nil && block.field("arguments").objectValue != nil)
                }
            }
        }
    }
}

final class PiModelRace: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<NativeJSONValue, Error>?
    private var result: Result<NativeJSONValue, Error>?
    func install(_ continuation: CheckedContinuation<NativeJSONValue, Error>) {
        lock.lock(); defer { lock.unlock() }
        if let result { continuation.resume(with: result) }
        else { self.continuation = continuation }
    }
    func resolve(_ result: Result<NativeJSONValue, Error>) {
        lock.lock(); defer { lock.unlock() }
        guard self.result == nil else { return }
        self.result = result
        continuation?.resume(with: result)
        continuation = nil
    }
}

actor NativePiModelBroker {
    let ledger: PiModelLedger
    let channel: String
    let expires: Date
    let executor: any PiMockModelExecutor
    let timeout: Duration
    let tools: (any NativeRuntimeToolServing)?
    private var toolSnapshots: [String: NativeRuntimeToolSnapshot] = [:]
    private var scopes: [String: NativeModelScope] = [:]
    private var active: [String: (String, Task<NativeJSONValue, Error>, PiModelRace)] = [:]
    private var toolActive: [String: (NativeModelScope, Task<NativeJSONValue, Error>, PiModelRace)] = [:]
    private var canceled = Set<String>()
    private var closed = false
    private var quarantined = false
    init(ledger: PiModelLedger, channel: String, executor: any PiMockModelExecutor = PiFixtureModel(), expires: Date = Date().addingTimeInterval(600), timeout: Duration = .seconds(3), tools: (any NativeRuntimeToolServing)? = nil) {
        self.tools = tools
        self.ledger = ledger; self.channel = channel; self.executor = executor; self.expires = expires; self.timeout = timeout
    }
    func retryDocument(_ subject: String) async throws {
        try nativeCheck(!closed && Date() < expires, .unauthorized)
        try await executor.retryDocument(subject)
        try ledger.retryDocument(subject)
        quarantined = try ledger.hasUncertainty()
    }
    func authorize(_ value: NativeJSONValue) throws -> NativeModelScope {
        try nativeCheck(!closed && !quarantined && Date() < expires && scopes.count < ledger.requestLimit + 4, .unauthorized)
        let scope = try NativeModelScope(value, profile: ledger.profile)
        try nativeCheck(!scopes.values.contains { $0.subject == scope.subject }, .duplicate)
        try ledger.bind(scope)
        scopes[scope.id] = scope
        return scope
    }
    func complete(_ value: NativeJSONValue) async throws -> NativeJSONValue {
        try await executor.validateOwner()
        try nativeCheck(!closed && Date() < expires, .unauthorized)
        try nativeCheck(!quarantined, .uncertain)
        let scope = try toolRequestScope(value)
        let snapshot = try await toolSnapshot(scope)
        let request = try await executor.prepareRequest(PiModelRequest(value, scope: scope, channel: channel, hostTools: snapshot.schemas, hostToolRevision: snapshot.revision, hostToolAuthority: tools))
        try await executor.validateRequest(request)
        try Task.checkCancellation()
        try nativeCheck(!closed && !quarantined && Date() < expires && scopes[scope.id]?.binding == scope.binding, .unauthorized)
        try nativeCheck(!canceled.contains(request.id), .canceled)
        try nativeCheck(!active.values.contains { $0.0 == scope.role }, .unavailable)
        if let saved = try ledger.reserve(request) {
            try await executor.validateOwner()
            try nativeCheck(!closed && !quarantined && !canceled.contains(request.id), .unauthorized)
            try await executor.validateRequest(request)
            try Task.checkCancellation()
            try nativeCheck(!closed && !quarantined && Date() < expires && !canceled.contains(request.id) && scopes[scope.id]?.binding == scope.binding, .unauthorized)
            try nativeCheck(try await toolSnapshot(scope) == snapshot, .unauthorized)
            try PiModelReply.validate(saved, request: request)
            return saved
        }
        let operation = Task { [executor] in
            do { try await request.validateHostTools() } catch where !(error is CancellationError) { throw PiNoSpendRejection(error: error) }
            return try await executor.complete(request)
        }
        let race = PiModelRace()
        active[request.id] = (scope.role, operation, race)
        let receiver = Task { race.resolve(await operation.result) }
        let timer = Task { [timeout] in
            try? await Task.sleep(for: timeout)
            if !Task.isCancelled { operation.cancel(); race.resolve(.failure(NativeBrokerError.unavailable)) }
        }
        defer { timer.cancel(); receiver.cancel(); active.removeValue(forKey: request.id) }
        let reply: NativeJSONValue
        var rejection: Error?
        do {
            reply = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { race.install($0) }
            } onCancel: {
                operation.cancel(); race.resolve(.failure(CancellationError()))
            }
            try Task.checkCancellation()
            try nativeCheck(!closed && Date() < expires && !operation.isCancelled, .canceled)
            do { try await executor.validateRequest(request) } catch is CancellationError { throw CancellationError() } catch { rejection = error }
            try Task.checkCancellation()
            try nativeCheck(!closed && !quarantined && Date() < expires && !canceled.contains(request.id) && scopes[scope.id]?.binding == scope.binding, .unauthorized)
            try nativeCheck(try await toolSnapshot(scope) == snapshot, .unauthorized)
            try PiModelReply.validate(reply, request: request)
            try ledger.settle(request.id, reply: reply)
        } catch let noSpend as PiNoSpendRejection {
            ledger.reject(request.id)
            throw noSpend.error
        } catch {
            if error is PiInferenceNotDispatched {
                try ledger.notSent(request.id)
            } else {
                if request.scope.role != "document" { quarantined = true }
                ledger.uncertain(request.id)
            }
            throw error
        }
        if let rejection { throw rejection }
        return reply
    }
    func toolCatalog(_ scope: NativeModelScope) async throws -> [NativeToolSchema] {
        try await toolSnapshot(scope).schemas
    }
    func toolSnapshot(_ scope: NativeModelScope) async throws -> NativeRuntimeToolSnapshot {
        try await executor.validateOwner()
        try nativeCheck(!closed && !quarantined && Date() < expires && scopes[scope.id]?.binding == scope.binding, .unauthorized)
        let result = try await NativeRuntimeToolSnapshot.capture(scope: scope, authority: tools)
        if let expected = toolSnapshots[scope.id] { try nativeCheck(expected == result, .unauthorized) }
        else { toolSnapshots[scope.id] = result }
        try nativeCheck(!closed && !quarantined && Date() < expires && scopes[scope.id]?.binding == scope.binding, .unauthorized)
        return result
    }
    func toolRequestScope(_ value: NativeJSONValue) throws -> NativeModelScope {
        guard let scope = scopes[value.field("scope").stringValue ?? ""] else { throw NativeBrokerError.unauthorized }
        try nativeCheck(value.field("channel").stringValue == channel && value.field("profile").stringValue == scope.profile && value.field("subject").stringValue == scope.subject && value.field("role").stringValue == scope.role && value.field("mode").stringValue == scope.mode && value.field("assistant").stringValue == scope.assistant && value.field("conversation").stringValue == scope.conversation, .unauthorized)
        return scope
    }
    func validateDocumentHandoff(_ value: NativeJSONValue) async throws {
        try value.requireKeys(["op", "id", "channel", "profile", "scope", "subject", "role", "mode", "assistant", "conversation", "task_id"])
        _ = try checkedUUID(value.field("id"))
        _ = try checkedUUID(value.field("task_id"))
        let scope = try toolRequestScope(value)
        try nativeCheck(scope.role == "foreground" && scope.mode == "assistant", .unauthorized)
        _ = try await toolSnapshot(scope)
    }
    func toolOperation(_ value: NativeJSONValue) async throws -> NativeJSONValue {
        let op = value.field("op").stringValue
        var keys: Set<String> = ["op", "id", "channel", "profile", "scope", "subject", "role", "mode", "assistant", "conversation"]
        if op == "tool_call" { keys.formUnion(["call_id", "name", "arguments"]) }
        try value.requireKeys(keys)
        let id = try checkedUUID(value.field("id"))
        let scope = try toolRequestScope(value)
        let snapshot = try await toolSnapshot(scope)
        let catalog = snapshot.schemas
        try nativeCheck(!canceled.contains(id), .canceled)
        if op == "tool_catalog" { return .object(["tools": NativeRuntimeTools.wire(catalog)]) }
        try nativeCheck(op == "tool_call", .unauthorized)
        guard let tools, let revision = snapshot.revision, let name = value.field("name").stringValue, catalog.contains(where: { $0.name == name }) else { throw NativeBrokerError.unauthorized }
        let callID = try checkedToolID(value.field("call_id")), arguments = value.field("arguments")
        try PiModelRequest.arguments(arguments, name: name, scope: scope, hostTools: catalog)
        try nativeCheck(toolActive[id] == nil && !toolActive.values.contains(where: { $0.0.id == scope.id }), .duplicate)
        let digest = nativeSHA256(try NativeJSONValue.object(["binding": .string(scope.binding), "name": .string(name), "arguments": arguments, "revision": snapshot.revision.map(NativeJSONValue.string) ?? .null, "catalog": NativeRuntimeTools.wire(snapshot.schemas)]).sortedJSONData())
        if let saved = try ledger.reserveTool(scope: scope, id: callID, digest: digest) {
            try nativeCheck(try await toolSnapshot(scope) == snapshot, .unauthorized)
            try nativeCheck(!canceled.contains(id), .canceled)
            return .object(["value": saved])
        }
        let operation = Task {
            try nativeCheck(try await self.toolSnapshot(scope) == snapshot, .unauthorized)
            try Task.checkCancellation()
            return try await tools.call(scope: scope, id: callID, name: name, arguments: arguments, expectedRevision: revision)
        }
        let race = PiModelRace()
        toolActive[id] = (scope, operation, race)
        let receiver = Task { race.resolve(await operation.result) }
        let timer = Task {
            try? await Task.sleep(for: .seconds(20))
            if !Task.isCancelled { operation.cancel(); race.resolve(.failure(NativeBrokerError.unavailable)) }
        }
        defer { timer.cancel(); receiver.cancel(); toolActive.removeValue(forKey: id) }
        do {
            let result = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { race.install($0) }
            } onCancel: { operation.cancel(); race.resolve(.failure(CancellationError())) }
            try Task.checkCancellation()
            let current = try await toolSnapshot(scope)
            try nativeCheck(!canceled.contains(id) && !operation.isCancelled, .canceled)
            try nativeCheck(current == snapshot, .unauthorized)
            try nativeCheck(try result.sortedJSONData().count <= NativeRuntimeTools.resultBytes)
            try ledger.settleTool(scope: scope, id: callID, result: result)
            return .object(["value": result])
        } catch {
            operation.cancel()
            ledger.uncertainTool(scope: scope, id: callID)
            await tools.cancel(scope: scope)
            throw error
        }
    }
    func cancel(_ id: String) async {
        guard canceled.count < 128 else { await close(); return }
        canceled.insert(id)
        if let value = toolActive[id] {
            value.1.cancel(); value.2.resolve(.failure(CancellationError()))
            await tools?.cancel(scope: value.0)
        }
        if let value = active[id] { value.1.cancel(); value.2.resolve(.failure(CancellationError())) }
    }
    func revoke(subject: String) async {
        let owned = scopes.values.filter { $0.subject == subject }
        for scope in owned { scopes.removeValue(forKey: scope.id); toolSnapshots.removeValue(forKey: scope.id) }
        let calls = toolActive.filter { $0.value.0.subject == subject }.map(\.key)
        for id in calls { await cancel(id) }
        for scope in owned { await tools?.cancel(scope: scope) }
    }
    func close() async {
        closed = true
        for value in toolActive.values { value.1.cancel(); value.2.resolve(.failure(CancellationError())) }
        for value in active.values { value.1.cancel(); value.2.resolve(.failure(CancellationError())) }
        let owned = Array(scopes.values)
        scopes.removeAll()
        toolSnapshots.removeAll()
        for scope in owned { await tools?.cancel(scope: scope) }
    }
}
