// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "TandemPrototype",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "TandemSettingsPaths", targets: ["TandemSettingsPaths"]),
        .library(name: "TandemAssistantUI", targets: ["TandemAssistantUI"]),
        .executable(name: "TandemPrototype", targets: ["TandemPrototype"])
    ],
    targets: [
        .target(name: "TandemSettingsPaths"),
        .target(name: "TandemAssistantUI", dependencies: ["TandemSettingsPaths"]),
        .executableTarget(name: "TandemPrototype", dependencies: ["TandemAssistantUI"])
    ]
)
