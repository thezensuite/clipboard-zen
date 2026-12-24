// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "ClipboardZen",
    platforms: [.macOS(.v14)],
    products: [.library(name: "ClipboardModule", targets: ["ClipboardModule"])],
    dependencies: [
        .package(url: "https://github.com/thezensuite/zen-kit.git", revision: "4eb95e10f4e1dd7498ae991f3deb5f611bd3ff14")
    ],
    targets: [
        .target(name: "History", path: "Sources/Core"),
        .target(
            name: "ClipboardModule",
            dependencies: [
                "History",
                .product(name: "ZenProductEvents", package: "zen-kit"),
                .product(name: "ZenModule", package: "zen-kit"),
                .product(name: "ZenCompatibility", package: "zen-kit"),
                .product(name: "ZenSystem", package: "zen-kit"),
                .product(name: "ZenUI", package: "zen-kit")
            ],
            path: "Sources", exclude: ["Core", "Launcher"], sources: ["App", "Features", "Platform"]
        ),
        .executableTarget(
            name: "ClipboardZen",
            dependencies: ["ClipboardModule", .product(name: "ZenModule", package: "zen-kit")],
            path: "Sources/Launcher",
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .testTarget(name: "HistoryTests", dependencies: ["History", "ClipboardModule"], path: "Tests/CoreTests"),
        .testTarget(name: "SettingsTests", dependencies: [
            "History", "ClipboardModule",
            .product(name: "ZenCompatibility", package: "zen-kit"),
            .product(name: "ZenModule", package: "zen-kit"),
            .product(name: "ZenSnapshots", package: "zen-kit"),
            .product(name: "ZenSystem", package: "zen-kit"),
            .product(name: "ZenUI", package: "zen-kit")
        ])
    ]
)
