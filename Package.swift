// swift-tools-version: 6.4
import PackageDescription

let strictSettings: [SwiftSetting] = [
    .enableUpcomingFeature("ExistentialAny"),
]

let package = Package(
    name: "StiriRO",
    defaultLocalization: "ro",
    platforms: [.macOS(.v27)],
    products: [
        .executable(name: "StiriRO", targets: ["StiriRO"]),
        .library(name: "StiriCore", targets: ["StiriCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/scinfu/SwiftSoup.git", from: "2.9.0"),
    ],
    targets: [
        .target(
            name: "StiriCore",
            dependencies: [.product(name: "SwiftSoup", package: "SwiftSoup")],
            swiftSettings: strictSettings,
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "StiriRO",
            dependencies: ["StiriCore"],
            resources: [.copy("Resources/Logos")],
            swiftSettings: strictSettings
        ),
        .testTarget(
            name: "StiriCoreTests",
            dependencies: ["StiriCore"],
            resources: [.copy("Fixtures")],
            swiftSettings: strictSettings
        ),
    ],
    swiftLanguageModes: [.v6]
)
