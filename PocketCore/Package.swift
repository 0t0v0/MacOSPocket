// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "PocketCore",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "PocketCore", targets: ["PocketCore"]),
    ],
    targets: [
        // System zlib (ships with the iOS/macOS SDKs and is available on Linux via zlib1g-dev).
        .systemLibrary(name: "CZlib", path: "Sources/CZlib"),
        .target(name: "PocketCore", dependencies: ["CZlib"]),
        .executableTarget(name: "rfbprobe", dependencies: ["PocketCore"]),
        .testTarget(name: "PocketCoreTests", dependencies: ["PocketCore"]),
    ]
)
