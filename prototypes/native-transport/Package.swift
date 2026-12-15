// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "TandemNativeTransport",
    platforms: [.macOS(.v14)],
    targets: [
        .systemLibrary(name: "CSQLite"),
        .executableTarget(name: "TandemNativeTransport", dependencies: ["CSQLite"])
    ]
)
