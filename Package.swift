// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Slim",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SlimCore", targets: ["SlimCore"]),
        .executable(name: "SlimApp", targets: ["SlimApp"])
    ],
    targets: [
        .target(name: "SlimCore"),
        .executableTarget(name: "SlimApp", dependencies: ["SlimCore"]),
        .testTarget(name: "SlimAppTests", dependencies: ["SlimApp", "SlimCore"]),
        .testTarget(name: "SlimCoreTests", dependencies: ["SlimCore"])
    ]
)
