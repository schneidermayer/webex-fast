// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "webex-fast",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "webex-fast", targets: ["WebexFast"])],
    targets: [
        .target(name: "WebexCore", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(name: "WebexFast", dependencies: ["WebexCore"], resources: [.copy("AppIcon.icns")]),
        .testTarget(name: "WebexCoreTests", dependencies: ["WebexCore"]),
        .testTarget(name: "WebexFastTests", dependencies: ["WebexFast", "WebexCore"]),
    ]
)
