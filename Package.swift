// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Shotman",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ShotmanCore", targets: ["ShotmanCore"]),
        .executable(name: "shotman", targets: ["shotman"]),
        .executable(name: "ShotmanApp", targets: ["ShotmanApp"]),
    ],
    targets: [
        .target(name: "ShotmanCore"),
        .executableTarget(name: "shotman", dependencies: ["ShotmanCore"]),
        .executableTarget(name: "ShotmanApp", dependencies: ["ShotmanCore"]),
        .testTarget(name: "ShotmanCoreTests", dependencies: ["ShotmanCore"]),
    ]
)
