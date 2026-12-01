// swift-tools-version: 6.1

import PackageDescription

let package = Package(
    name: "GoldenImage",
    platforms: [
        .macOS(.v15),
        .iOS(.v18),
    ],
    products: [
        .library(
            name: "GoldenImage",
            targets: ["GoldenImage"]
        ),
        .executable(
            name: "golden-image-compare",
            targets: ["GoldenImageCLI"]
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.3.0"),
        .package(url: "https://github.com/schwa/MetalCompilerPlugin", .upToNextMinor(from: "0.4.1")),
    ],
    targets: [
        .target(
            name: "GoldenImage",
            exclude: [
                "TextureComparison.metal"
            ],
            resources: [
                .copy("Resources/lpips-alex.bin")
            ],
            swiftSettings: [
                .define("METAL_COMPILER_PLUGIN_DEBUG", .when(configuration: .debug))
            ],
            plugins: [
                .plugin(name: "MetalCompilerPlugin", package: "MetalCompilerPlugin")
            ]
        ),
        .executableTarget(
            name: "GoldenImageCLI",
            dependencies: [
                "GoldenImage",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .testTarget(
            name: "GoldenImageTests",
            dependencies: ["GoldenImage"],
            resources: [
                .process("Resources")
            ]
        ),
    ]
)
