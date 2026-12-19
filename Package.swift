// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SyncFoldr",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SyncFoldrCore", targets: ["SyncFoldrCore"]),
        .executable(name: "SyncFoldr", targets: ["SyncFoldr"]),
    ],
    targets: [
        .target(
            name: "SyncFoldrCore",
            path: "Sources/SyncFoldrCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "SyncFoldr",
            dependencies: ["SyncFoldrCore"],
            path: "Sources/SyncFoldr",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "SyncFoldrCoreTests",
            dependencies: ["SyncFoldrCore"],
            path: "Tests/SyncFoldrCoreTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ],
    swiftLanguageModes: [.v5]
)
