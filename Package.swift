// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "webex-lite",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "webex-lite", targets: ["WebexLite"])],
    targets: [
        .target(name: "WebexCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "WebexLite", dependencies: ["WebexCore"], resources: [.copy("AppIcon.icns")]),
        .testTarget(name: "WebexCoreTests", dependencies: ["WebexCore"]),
        .testTarget(name: "WebexLiteTests", dependencies: ["WebexLite", "WebexCore"]),
    ]
)
