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
            sources: ["CardSearchFilter.swift", "XMageConnectionEndpointSettings.swift", "XMageSessionClientState.swift", "XMageDiagnosticsExport.swift", "XMageTableOptionSelection.swift", "XMageAsyncRPCPolicy.swift", "XMageNativeSessionModels.swift", "XMageSessionController.swift"]
        ),
        .target(
            name: "CardImageKit",
            path: "XMage/CardImageKit"
        ),
        .testTarget(
            name: "CardImageKitIntegrationTests",
            dependencies: ["CardImageKit"],
            path: "Tests/CardImageKitIntegrationTests"
        ),
        .testTarget(
            name: "CardSearchCoreTests",
            dependencies: ["CardSearchCore"],
            path: "Tests/CardSearchCoreTests"
        )
    ]
)
