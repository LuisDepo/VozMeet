// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "VozMeetApp",
    platforms: [.macOS("27.0")],
    products: [.executable(name: "VozMeet", targets: ["VozMeet"])],
    dependencies: [
        .package(path: "../Engine"),
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.7.0"),
    ],
    targets: [
        .executableTarget(
            name: "VozMeet",
            dependencies: [.product(name: "VozMeetCore", package: "Engine"), .product(name: "Sparkle", package: "Sparkle")],
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]),
    ]
)
