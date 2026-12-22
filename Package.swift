// swift-tools-version: 6.4
import PackageDescription

let strictSettings: [SwiftSetting] = [
    .enableUpcomingFeature("ExistentialAny"),
]

let package = Package(
    name: "StiriRO",
    defaultLocalization: "ro",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "StiriRO", targets: ["StiriRO"]),
        .library(name: "StiriCore", targets: ["StiriCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/scinfu/SwiftSoup.git", from: "2.9.0"),
        .package(url: "https://github.com/sparkle-project/Sparkle.git", from: "2.11.0"),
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
            dependencies: [
                "StiriCore",
                .product(name: "Sparkle", package: "Sparkle", condition: .when(platforms: [.macOS])),
            ],
            resources: [.copy("Resources/Logos")],
            swiftSettings: strictSettings,
            // Linked explicitly: SwiftPM builds without Xcode do not auto-link these, which left
            // AVKit out of the process and crashed SwiftUI's VideoPlayer (`_AVKit_SwiftUI`).
            linkerSettings: [
                .linkedFramework("AVKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("WebKit"),
                // Sparkle.framework travels in Contents/Frameworks (scripts/package.sh).
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
            ]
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
