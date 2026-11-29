// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "CamScout",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "CamKit", targets: ["CamKit"]),
        .executable(name: "camscout", targets: ["camscout"]),
    ],
    targets: [
        .target(name: "CamKit"),
        .executableTarget(name: "camscout", dependencies: ["CamKit"]),
        .testTarget(name: "CamKitTests", dependencies: ["CamKit"]),
    ]
)
