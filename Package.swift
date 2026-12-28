// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "CardSearchCore",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(
            name: "CardSearchCore",
            targets: ["CardSearchCore"]
        )
    ],
    targets: [
        .target(
            name: "CardSearchCore",
            path: "XMage",
            sources: ["CardSearchFilter.swift"]
        ),
        .testTarget(
            name: "CardSearchCoreTests",
            dependencies: ["CardSearchCore"],
            path: "Tests/CardSearchCoreTests"
        )
    ]
)
