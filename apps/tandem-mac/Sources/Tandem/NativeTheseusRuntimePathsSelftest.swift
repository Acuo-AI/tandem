import Foundation

enum NativeTheseusRuntimePathsSelftest {
    static func run() throws {
        let resources = FileManager.default.temporaryDirectory.appendingPathComponent("runtime-paths-" + UUID().uuidString).resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: resources) }
        let bundle = resources.appendingPathComponent("TandemRuntime", isDirectory: true)
        let root = bundle.appendingPathComponent("repo", isDirectory: true)
        let application = root.appendingPathComponent("services/theseus-runtime")
        let dependency = application.appendingPathComponent("node_modules/@acuo/theseus")
        let bin = bundle.appendingPathComponent("node/bin")
        try FileManager.default.createDirectory(at: dependency, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let script = application.appendingPathComponent("sidecar.mjs")
        try Data().write(to: script)
        try Data().write(to: application.appendingPathComponent("runtime.mjs"))
        try Data().write(to: application.appendingPathComponent("host.mjs"))
        try FileManager.default.createDirectory(at: dependency.appendingPathComponent(".build"), withIntermediateDirectories: true)
        try Data().write(to: dependency.appendingPathComponent(".build/index.js"))
        let engine = dependency.appendingPathComponent(".build/module.js")
        try Data().write(to: engine)
        let module = NativeTheseusRuntimePaths.RequiredModule.engine.key
        let metadata = Data(#"{"name":"@acuo/theseus","exports":{".":{"import":"./.build/index.js"},"\#(module)":{"import":"./.build/module.js"}}}"#.utf8)
        try metadata.write(to: dependency.appendingPathComponent("package.json"))
        let executable = bin.appendingPathComponent("node")
        try Data().write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let found = try NativeTheseusRuntimePaths.locate(NativeRuntimePaths.source(root: root, searchPath: ".:relative:" + bin.path))
        try nativeCheck(found.executable == executable && found.script == script)
        let linkedBin = resources.appendingPathComponent("linked-bin")
        try FileManager.default.createDirectory(at: linkedBin, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: linkedBin.appendingPathComponent("node").path, withDestinationPath: executable.path)
        let linked = try NativeRuntimePaths.source(root: root, searchPath: linkedBin.path)
        try nativeCheck(linked.node == executable.resolvingSymlinksInPath())
        try refuses { _ = try NativeRuntimePaths.source(root: root, searchPath: ".:relative:") }
        let files = try NativeRuntimePaths.inventory(bundle).map { path in
            ["path": path, "sha256": nativeSHA256(try Data(contentsOf: bundle.appendingPathComponent(path)))]
        }
        let payload: [String: Any] = ["schema": 1, "platform": "macos-arm64", "node": "node/bin/node", "repo": "repo", "files": files]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let seal = nativeSHA256(data)
        try data.write(to: bundle.appendingPathComponent("manifest.json"))
        let paths = try NativeRuntimePaths.verified(resources: resources, seal: seal)
        let packaged = try NativeTheseusRuntimePaths.locate(paths)
        try nativeCheck(paths.python == nil && packaged.executable == executable && packaged.script == script)
        try refuses { _ = try NativeRuntimePaths.verified(resources: resources, seal: "") }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: executable.path)
        try refuses { _ = try NativeRuntimePaths.verified(resources: resources, seal: seal) }
        try refuses { _ = try NativeRuntimePaths.source(root: root, searchPath: bin.path) }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        try FileManager.default.removeItem(at: engine)
        try refuses { _ = try NativeTheseusRuntimePaths.locate(paths) }
        try Data().write(to: engine)
        let package = dependency.appendingPathComponent("package.json")
        try Data(#"{"name":"@acuo/theseus","exports":{".":{"import":"./.build/index.js"}}}"#.utf8).write(to: package)
        try refuses { _ = try NativeTheseusRuntimePaths.locate(paths) }
        try FileManager.default.removeItem(at: package)
        try refuses { _ = try NativeTheseusRuntimePaths.locate(NativeRuntimePaths.source(root: root, searchPath: bin.path)) }
        try refuses { _ = try NativeTheseusRuntimePaths.locate(paths) }
        try refuses { _ = try NativeRuntimePaths.verified(resources: resources, seal: seal) }
        try metadata.write(to: package)
        try FileManager.default.removeItem(at: script)
        try refuses { _ = try NativeTheseusRuntimePaths.locate(paths) }
        try refuses { _ = try NativeRuntimePaths.verified(resources: resources, seal: seal) }
        print("PASS: local execution paths require installed source dependencies or verified package locations")
    }

    private static func refuses(_ action: () throws -> Void) throws {
        do { try action() } catch { return }
        throw NativeBrokerError.invalid
    }
}
