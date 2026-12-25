// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AuraCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "AgentKit", targets: ["AgentKit"]),
        .library(name: "AgentACP", targets: ["AgentACP"]),
    ],
    targets: [
        .target(name: "AgentKit"),
        .target(name: "AgentACP", dependencies: ["AgentKit"]),
        .testTarget(name: "AgentACPTests", dependencies: ["AgentACP"], resources: [.copy("fake-agent.py")]),
    ]
)
