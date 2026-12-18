// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "QAKit",
    platforms: [
        .iOS(.v18),
    ],
    products: [
        .library(
            name: "QAKitCore",
            targets: ["QAKitCore"]
        ),
        .library(
            name: "QAKitUI",
            targets: ["QAKitUI"]
        ),
    ],
    targets: [
        .target(
            name: "QAKitCore",
            swiftSettings: [
                .swiftLanguageMode(.v5),
            ]
        ),
        .target(
            name: "QAKitUI",
            dependencies: ["QAKitCore"],
            swiftSettings: [
                .swiftLanguageMode(.v5),
            ]
        ),
        .testTarget(
            name: "QAKitCoreTests",
            dependencies: ["QAKitCore"],
            swiftSettings: [
                .swiftLanguageMode(.v5),
            ]
        ),
    ]
)
