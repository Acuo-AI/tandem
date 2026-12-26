import Foundation

enum NativePiRuntimePaths {
    static func expanded(_ arguments: [String], resources: URL? = Bundle.main.resourceURL) throws -> [String] {
        try nativeCheck(arguments.count.isMultiple(of: 2))
        var options: [String: String] = [:]
        for offset in stride(from: 0, to: arguments.count, by: 2) {
            try nativeCheck(options[arguments[offset]] == nil)
            options[arguments[offset]] = arguments[offset + 1]
        }
        let explicit = Set(options.keys).intersection(["--repo", "--python", "--node"])
        if !explicit.isEmpty {
            try nativeCheck(explicit.count == 3)
            return arguments
        }
        let paths = try NativeRuntimePaths.packaged(resources: resources)
        guard let python = paths.python else { throw NativeBrokerError.unavailable }
        return arguments + (options["--port"] == nil ? ["--port", "0"] : []) + [
            "--repo", paths.repository.path, "--python", python.path, "--node", paths.node.path,
        ]
    }
}
