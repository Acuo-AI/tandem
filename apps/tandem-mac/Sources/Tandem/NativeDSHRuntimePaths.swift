import Foundation

enum NativeDSHRuntimePaths {
    enum Failure: Error, LocalizedError {
        case missing
        var errorDescription: String? { "The local execution files are unavailable. Rebuild or reinstall Tandem." }
    }

    static func resolve() throws -> (executable: URL, script: URL) {
        do { return try locate(NativeRuntimePaths.resolve()) }
        catch { throw Failure.missing }
    }

    static func locate(_ paths: NativeRuntimePaths) throws -> (executable: URL, script: URL) {
        let application = paths.repository.appendingPathComponent("services/dsh-runtime")
        let script = application.appendingPathComponent("sidecar.mjs")
        let dependency = application.appendingPathComponent("node_modules/@deepseek-ai/dsh-session/package.json")
        guard regular(script), regular(dependency) else { throw Failure.missing }
        return (paths.node, script)
    }

    private static func regular(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }
}
