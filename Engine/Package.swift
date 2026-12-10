// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "VozMeetEngine",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "VozMeetCore", targets: ["VozMeetCore"]),
        .executable(name: "vozmeet", targets: ["vozmeet"]),
    ],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.6"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
    ],
    targets: [
        .target(name: "VozMeetCore", dependencies: [.product(name: "FluidAudio", package: "FluidAudio")]),
        .executableTarget(
            name: "vozmeet",
            dependencies: ["VozMeetCore", .product(name: "ArgumentParser", package: "swift-argument-parser")]),
        .testTarget(name: "VozMeetCoreTests", dependencies: ["VozMeetCore"]),
    ]
)
