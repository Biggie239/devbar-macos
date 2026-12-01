// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DevBar",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "DevBar", targets: ["DevBar"])
    ],
    targets: [
        .target(name: "DevBarCore"),
        .executableTarget(name: "DevBar", dependencies: ["DevBarCore"]),
        .testTarget(name: "DevBarCoreTests", dependencies: ["DevBarCore"])
    ]
)
