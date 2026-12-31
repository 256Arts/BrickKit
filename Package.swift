// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "BrickKit",
    defaultLocalization: "en",
    platforms: [
        .iOS(.v26),
        .macOS(.v26),
        .visionOS(.v26),
    ],
    products: [
        // Catalog (`BrickLink.Catalog`, the BKCT file), price guide/picture caches, currency, provider protocols.
        .library(name: "BrickCore", targets: ["BrickCore"]),
        // Lots and inventories: editing, filtering, merging, part-out, pricing, .bsx/BrickLink XML/CSV.
        .library(name: "BrickInventoryTools", targets: ["BrickInventoryTools"]),
        // Our own published catalog: download/update source for `CatalogStore`.
        .library(name: "BrickCatalog", targets: ["BrickCatalog"]),
        // Generator for our published catalog from BrickLink's catalog downloads.
        .library(name: "BrickCatalogBuilder", targets: ["BrickCatalogBuilder"]),
        .executable(name: "brick-catalog", targets: ["brick-catalog"]),
        // BrickLink's official Store API (OAuth 1.0a, per-user keys).
        .library(name: "BrickLinkAPI", targets: ["BrickLinkAPI"]),
        .library(name: "BrickOwl", targets: ["BrickOwl"]),
        // Web data with no API: BrickLink sales history and part-out value, Brickset retail deals.
        .library(name: "BrickLinkWeb", targets: ["BrickLinkWeb"]),
        .library(name: "BricksetWeb", targets: ["BricksetWeb"]),
        // The app layer: workspace, documents, iCloud library, BrickLink account (over any `AccountService`), orders.
        .library(name: "BrickWorkspace", targets: ["BrickWorkspace"]),
        // A BrickWorkspace `AccountService` over BrickLink's official API (the member's own keys).
        .library(name: "BrickLinkAPIAccount", targets: ["BrickLinkAPIAccount"]),
    ],
    dependencies: [
        .package(url: "https://github.com/scinfu/SwiftSoup", from: "2.8.0"),
    ],
    targets: [
        .target(name: "BrickCore"),
        .target(name: "BrickInventoryTools", dependencies: ["BrickCore"], resources: [.copy("RebrickableMapping.json.xz")]),
        .target(name: "BrickCatalog", dependencies: ["BrickCore"]),
        .target(name: "BrickCatalogBuilder", dependencies: ["BrickCore"]),
        .executableTarget(name: "brick-catalog", dependencies: ["BrickCatalogBuilder", "BrickCatalog", "BrickCore"]),
        .target(name: "BrickLinkAPI", dependencies: ["BrickCore"]),
        .target(name: "BrickOwl", dependencies: ["BrickCore", "BrickInventoryTools"]),
        .target(name: "BricksetWeb", dependencies: ["SwiftSoup"]),
        .target(name: "BrickLinkWeb", dependencies: ["BrickCore", "BricksetWeb"]),
        .target(name: "BrickWorkspace", dependencies: ["BrickCore", "BrickInventoryTools", "BrickOwl"]),
        .target(name: "BrickLinkAPIAccount", dependencies: ["BrickLinkAPI", "BrickWorkspace"]),
        .testTarget(name: "BrickCoreTests", dependencies: ["BrickCore"]),
        .testTarget(name: "BrickInventoryToolsTests", dependencies: ["BrickInventoryTools"], resources: [.copy("Fixtures")]),
        .testTarget(name: "BrickCatalogTests", dependencies: ["BrickCatalog"]),
        .testTarget(name: "BrickCatalogBuilderTests", dependencies: ["BrickCatalogBuilder"]),
        .testTarget(name: "BrickLinkAPITests", dependencies: ["BrickLinkAPI"]),
        .testTarget(name: "BrickOwlTests", dependencies: ["BrickOwl", "BrickInventoryTools", "BrickCore"]),
        .testTarget(name: "BrickLinkWebTests", dependencies: ["BrickLinkWeb"]),
        .testTarget(name: "BricksetWebTests", dependencies: ["BricksetWeb"]),
        .testTarget(name: "BrickLinkAPIAccountTests", dependencies: ["BrickLinkAPIAccount"]),
        .testTarget(name: "BrickWorkspaceTests", dependencies: ["BrickWorkspace"], resources: [.copy("Fixtures")]),
    ]
)
