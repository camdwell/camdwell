// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "CamScout",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "CamDiscovery", targets: ["CamDiscovery"]),
        .executable(name: "camscout", targets: ["camscout"]),
    ],
    targets: [
        .target(name: "CamDiscovery"),
        .executableTarget(name: "camscout", dependencies: ["CamDiscovery"]),
    ]
)
