// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "CursorConfine",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "ProfileLauncher", targets: ["ProfileLauncher"]),
        .executable(name: "CursorConfine", targets: ["CursorConfine"]),
    ],
    targets: [
        .target(name: "ProfileSupport"),
        .executableTarget(name: "ProfileLauncher", dependencies: ["ProfileSupport"]),
        .executableTarget(
            name: "CursorConfine",
            dependencies: ["ProfileSupport"],
            path: "Sources/CursorConfine"
        ),
        .testTarget(
            name: "CursorConfineTests",
            dependencies: ["CursorConfine", "ProfileSupport"],
            path: "Tests/CursorConfineTests"
        ),
    ]
)
