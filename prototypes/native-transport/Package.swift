// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "TandemNativeTransport",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "../assistant-ui")],
    targets: [
        .systemLibrary(name: "CSQLite"),
        .executableTarget(name: "TandemNativeTransport", dependencies: [
            "CSQLite",
            .product(name: "TandemSettingsPaths", package: "assistant-ui")
        ])
    ]
)
