// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "i860Xp",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "i860Xp", targets: ["i860Xp"])
    ],
    targets: [
        .target(name: "i860Xp"),
        .testTarget(name: "i860XpTests", dependencies: ["i860Xp"], path: "Tests")
    ]
)
