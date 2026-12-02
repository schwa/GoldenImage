// swift-tools-version: 6.3

import PackageDescription

let package = Package(
    name: "ImageCompareSupport",
    platforms: [
        .macOS(.v26),
        .iOS(.v26),
    ],
    products: [
        .library(
            name: "ImageCompareSupport",
            targets: ["ImageCompareSupport"]
        ),
    ],
    dependencies: [
        .package(name: "GoldenImage", path: "../../../.."),
    ],
    targets: [
        .target(
            name: "ImageCompareSupport",
            dependencies: [
                .product(name: "GoldenImage", package: "GoldenImage"),
            ]
        ),
        .testTarget(
            name: "ImageCompareSupportTests",
            dependencies: ["ImageCompareSupport"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
