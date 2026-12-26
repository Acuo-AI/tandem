import Foundation

enum NativeTheseusRuntimePaths {
    enum Failure: Error, LocalizedError {
        case missing
        var errorDescription: String? { "The local execution files are unavailable. Rebuild or reinstall Tandem." }
    }

    static func resolve() throws -> (executable: URL, script: URL) {
        do { return try locate(NativeRuntimePaths.resolve()) }
        catch { throw Failure.missing }
    }

    enum RequiredModule: String, CaseIterable {
        case engine

        var key: String { "./" + rawValue }
    }

    static func locate(_ paths: NativeRuntimePaths) throws -> (executable: URL, script: URL) {
        let application = paths.repository.appendingPathComponent("services/theseus-runtime")
        let script = application.appendingPathComponent("sidecar.mjs")
        let dependency = application.appendingPathComponent("node_modules/@acuo/theseus")
        guard regular(script), regular(application.appendingPathComponent("runtime.mjs")),
              regular(application.appendingPathComponent("host.mjs")),
              let data = try? Data(contentsOf: dependency.appendingPathComponent("package.json")),
              let package = try? JSONDecoder().decode(Package.self, from: data),
              package.name == "@acuo/theseus", package.exports["."] != nil,
              RequiredModule.allCases.allSatisfy({ package.exports[$0.key] != nil }),
              package.exports.values.allSatisfy({ regular(dependency.appendingPathComponent($0.entry)) }) else {
            throw Failure.missing
        }
        return (paths.node, script)
    }

    @concurrent
    static func loadWorker(_ load: @Sendable () throws -> NativeHostWorker) async throws -> NativeHostWorker {
        try Task.checkCancellation()
        let worker = try load()
        try Task.checkCancellation()
        return worker
    }

    static func worker() throws -> NativeHostWorker {
        let location = try resolve()
        let folder = location.script.deletingLastPathComponent()
        return NativeHostWorker(node: location.executable, script: folder.appendingPathComponent("host.mjs"),
                                modules: folder.appendingPathComponent("node_modules"))
    }

    private struct Package: Decodable {
        struct Module: Decodable {
            let entry: String
            enum CodingKeys: String, CodingKey { case entry = "import" }
        }
        let name: String
        let exports: [String: Module]
    }

    private static func regular(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }
}
