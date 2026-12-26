import Foundation
import Darwin

final class PiCheckpointLedger: @unchecked Sendable {
    let path: URL
    let id: String
    private let mutex = NSLock()
    private var fileLock: Int32 = -1
    private var directory: Int32 = -1
    private var value: [String: NativeJSONValue]
    private var fields: [String: NativeJSONValue]
    init(path: URL, id: String) throws {
        _ = try checkedUUID(.string(id))
        var leaf = stat()
        try nativeCheck(lstat(path.path, &leaf) == 0 && leaf.st_mode & S_IFMT == S_IFREG, .storage)
        let canonical = try piCanonical(path)
        var ancestor = canonical.deletingLastPathComponent()
        while true {
            var info = stat()
            try nativeCheck(lstat(ancestor.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR && [0, getuid()].contains(info.st_uid), .storage)
            try nativeCheck(info.st_mode & 0o022 == 0 || (info.st_uid == 0 && info.st_mode & S_ISVTX != 0), .storage)
            if ancestor.path == "/" { break }
            ancestor.deleteLastPathComponent()
        }
        let parent = open(canonical.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        try nativeCheck(parent >= 0, .storage)
        var parentInfo = stat()
        guard fstat(parent, &parentInfo) == 0, parentInfo.st_uid == getuid(), parentInfo.st_mode & 0o022 == 0 else { close(parent); throw NativeBrokerError.storage }
        directory = parent
        self.path = canonical; self.id = id
        let lockPath = canonical.appendingPathExtension("checkpoint-lock")
        let descriptor = openat(parent, lockPath.lastPathComponent, O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard descriptor >= 0 else { close(parent); directory = -1; throw NativeBrokerError.storage }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_uid == getuid(), info.st_nlink == 1, info.st_mode & 0o077 == 0, info.st_mode & S_IFMT == S_IFREG, flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { close(descriptor); close(parent); directory = -1; throw NativeBrokerError.storage }
        fileLock = descriptor
        do {
            let file = openat(parent, canonical.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
            try nativeCheck(file >= 0, .storage)
            defer { close(file) }
            try nativeCheck(fstat(file, &info) == 0 && info.st_uid == getuid() && info.st_nlink == 1 && info.st_mode & 0o077 == 0 && info.st_mode & S_IFMT == S_IFREG && info.st_size > 0 && info.st_size <= 65536, .storage)
            var bytes = [UInt8](repeating: 0, count: 65537)
            let count = read(file, &bytes, bytes.count)
            try nativeCheck(count == info.st_size, .storage)
            let parsed = try NativeJSONValue.readJSON(Data(bytes.prefix(count)))
            guard let root = parsed.objectValue, let authorizations = root["checkpoint_authorizations"]?.objectValue, let fields = authorizations[id]?.objectValue else { throw NativeBrokerError.unauthorized }
            self.value = root; self.fields = fields
            try nativeCheck(root["total_authorized_usd"] == .number(200) && fields["state"] == .string("ready") && fields["model"] == .string(PiCheckpointPricing.model) && fields["prompt_digest"] == .string(PiCheckpointPricing.promptDigest) && fields["exclusive_owner"] == .bool(true) && fields["maximum_usd"] == .number(1), .unauthorized)
            guard case .number(let expiry) = fields["expires"] else { throw NativeBrokerError.unauthorized }
            try nativeCheck(expiry.isFinite && expiry > Date().timeIntervalSince1970 && expiry <= Date().timeIntervalSince1970 + 600, .unauthorized)
            let known = try PiProviderPreflight.nanos(root["prior_plus_cli_and_uncertainty_holds_usd"] ?? .null)
            let other = try PiProviderPreflight.nanos(parsed.field("code_review_cli").field("total_reported_cost_usd"))
            let prior = try PiProviderPreflight.nanos(root["last_known_prior_account_usage_usd"] ?? .null)
            let holds = try PiProviderPreflight.nanos(fields["uncertainty_holds_usd"] ?? .null)
            try nativeCheck(other + prior + holds == known && known <= 199_000_000_000, .budget)
        } catch { close(descriptor); close(parent); fileLock = -1; directory = -1; throw error }
    }
    deinit { if fileLock >= 0 { close(fileLock) }; if directory >= 0 { close(directory) } }
    private func commit(_ mutate: () -> Void) throws {
        let priorFields = fields, priorValue = value
        mutate()
        do { try save() } catch {
            fields = priorFields; value = priorValue
            try? save()
            throw error
        }
    }
    private func save() throws {
        var authorizations = value["checkpoint_authorizations"]!.objectValue!
        authorizations[id] = .object(fields)
        value["checkpoint_authorizations"] = .object(authorizations)
        let bytes = try NativeJSONValue.object(value).sortedJSONData()
        try nativeCheck(bytes.count <= 65536, .storage)
        let temporary = path.deletingLastPathComponent().appendingPathComponent(".checkpoint-" + UUID().uuidString)
        let descriptor = openat(directory, temporary.lastPathComponent, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        try nativeCheck(descriptor >= 0, .storage)
        defer { close(descriptor); _ = unlinkat(directory, temporary.lastPathComponent, 0) }
        try bytes.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let count = write(descriptor, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
                try nativeCheck(count > 0, .storage); offset += count
            }
        }
        try nativeCheck(fsync(descriptor) == 0, .storage)
        var original = stat()
        try nativeCheck(fstatat(directory, path.lastPathComponent, &original, AT_SYMLINK_NOFOLLOW) == 0 && original.st_uid == getuid() && original.st_nlink == 1 && original.st_mode & S_IFMT == S_IFREG && original.st_mode & 0o077 == 0, .storage)
        try nativeCheck(renameat(directory, temporary.lastPathComponent, directory, path.lastPathComponent) == 0, .storage)
        try nativeCheck(fsync(directory) == 0, .storage)
    }
    func consume() throws {
        mutex.lock(); defer { mutex.unlock() }
        try nativeCheck(fields["state"] == .string("ready"), .unauthorized)
        fields["state"] = .string("consumed"); fields["stage"] = .string("credential_pending")
        fields["models_requests"] = .number(0); fields["usage_requests"] = .number(0); fields["inference_requests"] = .number(0)
        try save()
    }
    func permit(binding: PiSelectedProfileBinding) throws -> PiCumulativeBudget {
        mutex.lock(); defer { mutex.unlock() }
        try nativeCheck(fields["state"] == .string("consumed"), .unauthorized)
        guard case .number(let expiry) = fields["expires"] else { throw NativeBrokerError.invalid }
        return try PiCumulativeBudget(id: id, ownerBinding: binding.digest, otherTestSpend: PiProviderPreflight.nanos(value["code_review_cli"]!.field("total_reported_cost_usd")), priorProviderUsage: PiProviderPreflight.nanos(value["last_known_prior_account_usage_usd"]!), uncertaintyHolds: PiProviderPreflight.nanos(fields["uncertainty_holds_usd"]!), externalReservations: 0, runAllowance: PiCheckpointPricing.reservation, expires: Date(timeIntervalSince1970: expiry), exclusiveOwner: true)
    }
    func stage(_ stage: String, additions: [String: NativeJSONValue] = [:]) throws {
        mutex.lock(); defer { mutex.unlock() }
        try commit {
            fields["stage"] = .string(stage)
            for (key, value) in additions { fields[key] = value }
        }
    }
    func metadata(_ kind: String) throws {
        mutex.lock(); defer { mutex.unlock() }
        let key = kind == "models" ? "models_requests" : "usage_requests"
        try nativeCheck(["models", "usage"].contains(kind) && fields[key] == .number(0) && fields["state"] == .string("consumed"), .unauthorized)
        try commit { fields[key] = .number(1); fields["stage"] = .string(kind + "_pending") }
    }
    func reserve(baseline: Int64, body: Data) throws {
        mutex.lock(); defer { mutex.unlock() }
        try nativeCheck(fields["state"] == .string("consumed") && fields["inference_requests"] == .number(0) && fields["models_requests"] == .number(1) && fields["usage_requests"] == .number(1) && baseline <= 200_000_000_000 - PiCheckpointPricing.reservation, .unauthorized)
        try commit {
            fields["inference_requests"] = .number(1); fields["reserved_nanos"] = .number(Double(PiCheckpointPricing.reservation)); fields["baseline_nanos"] = .number(Double(baseline)); fields["body_digest"] = .string(nativeSHA256(body)); fields["stage"] = .string("inference_pending")
            value["prior_plus_cli_and_uncertainty_holds_usd"] = .string(NSDecimalNumber(decimal: Decimal(baseline + PiCheckpointPricing.reservation) / 1_000_000_000).stringValue)
        }
    }
    func settle(_ reply: NativeJSONValue) throws {
        mutex.lock(); defer { mutex.unlock() }
        let cost = PiModelReply.costNanos(reply)
        guard case .number(let baseline) = fields["baseline_nanos"] else { throw NativeBrokerError.storage }
        try nativeCheck(fields["stage"] == .string("inference_pending") && cost >= 0 && cost <= PiCheckpointPricing.reservation, .storage)
        fields["charged_nanos"] = .number(Double(cost)); fields["reserved_nanos"] = .number(0); fields["state"] = .string("completed"); fields["stage"] = .string("settled")
        value["prior_plus_cli_and_uncertainty_holds_usd"] = .string(NSDecimalNumber(decimal: (Decimal(Int64(baseline)) + Decimal(cost)) / 1_000_000_000).stringValue)
        try save()
    }
    func report() -> NativeJSONValue { mutex.lock(); defer { mutex.unlock() }; return .object(fields) }
}
