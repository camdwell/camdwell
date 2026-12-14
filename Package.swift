// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Camdwell",
    platforms: [.macOS(.v13), .iOS(.v17)],
    products: [
        .library(name: "CamKit", targets: ["CamKit"]),
        .executable(name: "camdwell-scan", targets: ["camdwell-scan"]),
        .executable(name: "camdwell", targets: ["camdwell"]),
    ],
    targets: [
        .target(name: "CamKit", linkerSettings: [.linkedLibrary("dl", .when(platforms: [.linux]))]),
        // The server's own detector: ONNX Runtime, opened while the server runs (dlopen), never linked when it is built.
        // The apps do not use these two.
        .target(name: "COrt", exclude: ["onnxruntime/LICENSE", "onnxruntime/ThirdPartyNotices.txt"], linkerSettings: [.linkedLibrary("dl", .when(platforms: [.linux]))]),
        .target(name: "CamDetect", dependencies: ["CamKit", "COrt"]),
        .executableTarget(name: "camdwell-scan", dependencies: ["CamKit"]),
        .executableTarget(name: "camdwell", dependencies: ["CamKit", "CamDetect"]),
        .testTarget(name: "CamKitTests", dependencies: ["CamKit"]),
        // fake cameras on 127.0.0.1 (swift-testing); the fixtures are read from the source tree, not bundled
        .testTarget(name: "FakeCameraTests", dependencies: ["CamKit", "CamDetect"], exclude: ["Fixtures"]),
    ]
)
