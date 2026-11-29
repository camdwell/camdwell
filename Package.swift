// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "CamScout",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "CamKit", targets: ["CamKit"]),
        .executable(name: "camscout", targets: ["camscout"]),
        .executable(name: "homestead-server", targets: ["homestead-server"]),
    ],
    targets: [
        .target(name: "CamKit"),
        .executableTarget(name: "camscout", dependencies: ["CamKit"]),
        .executableTarget(name: "homestead-server", dependencies: ["CamKit"]),
        .testTarget(name: "CamKitTests", dependencies: ["CamKit"]),
    ]
)
