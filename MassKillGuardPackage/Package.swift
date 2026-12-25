// swift-tools-version: 6.4

import PackageDescription

let swiftSettings: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InternalImportsByDefault"),
    .enableUpcomingFeature("MemberImportVisibility"),
    .enableUpcomingFeature("ExistentialAny"),
]

let processInformationCore: Target.Dependency = .product(name: "ProcessInformationCore", package: "swift-proc")

let package = Package(
    name: "MassKillGuard",
    platforms: [
        .macOS(.v26),
    ],
    products: [
        .executable(name: "mass-kill-guard", targets: ["mass-kill-guard"]),
        // For the app and the system extension, which only Xcode can build.
        .library(name: "MassKillGuardInterface", targets: ["MassKillGuardInterface"]),
        .library(name: "MassKillGuardEngine", targets: ["MassKillGuardEngine"]),
        .library(name: "MassKillGuardApp", targets: ["MassKillGuardApp"]),
    ],
    dependencies: [
        // Not published yet, so this is where it lives on the author's Macs.
        .package(path: "/Volumes/Repositories/Private/Personal/Library/macOS/swift-endpoint-security"),
        .package(url: "https://github.com/Mx-Iris/swift-proc.git", from: "0.1.0"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.8.2"),
        .package(url: "https://github.com/Mx-Iris/FrameworkToolbox.git", from: "0.22.0"),
        // What the app needs for its windows. Nothing that the extension or the
        // command line links may depend on any of these.
        //
        // The `AppKitPlus` trait has to be on because this package links AppKitPlus
        // itself: without it both libraries declare `NSEdgeInsets: Equatable`, and
        // `==` is ambiguous wherever both are visible. Xcode does not rebuild a
        // dependency when a trait changes, so delete the derived data after that.
        .package(url: "https://github.com/Mx-Iris/UIFoundation", from: "0.55.0", traits: ["AppKitPlus"]),
        .package(url: "https://github.com/AppKitSupportProgram/AppKitPlus-Release", from: "0.31.0"),
        .package(url: "https://github.com/MxIris-Library-Forks/swift-navigation", from: "2.11.104"),
        .package(url: "https://github.com/SnapKit/SnapKit", .upToNextMajor(from: "6.0.0")),
    ],
    targets: [
        // What a kill would do and whether that is too much. Needs no root and
        // knows nothing about Endpoint Security.
        .target(
            name: "MassKillGuardCore",
            dependencies: [processInformationCore],
            swiftSettings: swiftSettings
        ),
        // What the guard and those who watch it have in common: its events, its
        // settings, and where they are.
        .target(
            name: "MassKillGuardInterface",
            dependencies: ["MassKillGuardCore"],
            swiftSettings: swiftSettings
        ),
        // The guard itself, whatever process it runs in.
        .target(
            name: "MassKillGuardEngine",
            dependencies: [
                "MassKillGuardCore",
                "MassKillGuardInterface",
                processInformationCore,
                .product(name: "EndpointSecurityEvents", package: "swift-endpoint-security"),
                .product(name: "FoundationToolbox", package: "FrameworkToolbox"),
            ],
            swiftSettings: swiftSettings
        ),
        // What the app knows and decides, without anything that is on the screen.
        .target(
            name: "MassKillGuardAppCore",
            dependencies: [
                "MassKillGuardCore",
                "MassKillGuardInterface",
                .product(name: "FoundationToolbox", package: "FrameworkToolbox"),
            ],
            swiftSettings: swiftSettings
        ),
        // Everything the windows are made of, under one name. Has no code of its own.
        .target(
            name: "MassKillGuardUI",
            dependencies: [
                .product(name: "UIFoundation", package: "UIFoundation"),
                .product(name: "UIFoundationToolbox", package: "UIFoundation"),
                .product(name: "AppKitNavigation", package: "swift-navigation"),
                .product(name: "AppKitPlus", package: "AppKitPlus-Release"),
                .product(name: "SnapKit", package: "SnapKit"),
            ],
            swiftSettings: swiftSettings
        ),
        // The one thing that the app links and imports. Has no code of its own.
        .target(
            name: "MassKillGuardApp",
            dependencies: [
                "MassKillGuardCore",
                "MassKillGuardInterface",
                "MassKillGuardAppCore",
                "MassKillGuardUI",
                .product(name: "FoundationToolbox", package: "FrameworkToolbox"),
            ],
            swiftSettings: swiftSettings
        ),
        .executableTarget(
            name: "mass-kill-guard",
            dependencies: [
                "MassKillGuardCore",
                "MassKillGuardInterface",
                "MassKillGuardEngine",
                processInformationCore,
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ],
            swiftSettings: swiftSettings
        ),
        // Ends real processes to see who is spared. Only runs in a virtual machine;
        // see ../Scripts/run-virtual-machine-checks.zsh.
        .executableTarget(
            name: "mass-kill-guard-checks",
            dependencies: ["MassKillGuardCore", "MassKillGuardInterface", "MassKillGuardEngine", processInformationCore],
            swiftSettings: swiftSettings
        ),
        .target(
            name: "TestingSupport",
            dependencies: ["MassKillGuardCore", processInformationCore],
            path: "Tests/TestingSupport",
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "MassKillGuardEngineTests",
            dependencies: [
                "MassKillGuardCore", "MassKillGuardInterface", "MassKillGuardEngine", "TestingSupport", processInformationCore,
            ],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "MassKillGuardAppCoreTests",
            dependencies: ["MassKillGuardCore", "MassKillGuardAppCore", "MassKillGuardInterface", "TestingSupport"],
            swiftSettings: swiftSettings
        ),
        .testTarget(
            name: "MassKillGuardCoreTests",
            dependencies: ["MassKillGuardCore", "TestingSupport"],
            swiftSettings: swiftSettings
        ),
    ]
)
