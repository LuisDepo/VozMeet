// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "VMBench",
    platforms: [.macOS("27.0")],
    products: [.executable(name: "vmbench", targets: ["VMBench"])],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.6"),
        .package(url: "https://github.com/argmaxinc/argmax-oss-swift.git", exact: "1.1.1"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
        .package(path: "../Engine"),
    ],
    targets: [
        .target(
            name: "BenchCore",
            dependencies: [
                .product(name: "FluidAudio", package: "FluidAudio"),
                .product(name: "WhisperKit", package: "argmax-oss-swift"),
                .product(name: "VozMeetCore", package: "Engine"),
            ]
        ),
        .executableTarget(
            name: "VMBench",
            dependencies: [
                "BenchCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .testTarget(name: "BenchCoreTests", dependencies: ["BenchCore"]),
    ]
)
