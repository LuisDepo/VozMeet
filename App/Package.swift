// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "VozMeetApp",
    platforms: [.macOS("27.0")],
    products: [.executable(name: "VozMeet", targets: ["VozMeet"])],
    dependencies: [.package(path: "../Engine")],
    targets: [
        .executableTarget(
            name: "VozMeet",
            dependencies: [.product(name: "VozMeetCore", package: "Engine")],
            swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
