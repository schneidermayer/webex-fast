// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "webex-lite",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "WebexCore", targets: ["WebexCore"]),
        .executable(name: "webex-lite", targets: ["WebexLite"]),
    ],
    targets: [
        .target(
            name: "WebexCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "WebexLite",
            dependencies: ["WebexCore"]
        ),
        .testTarget(
            name: "WebexCoreTests",
            dependencies: ["WebexCore"]
        ),
    ]
)
