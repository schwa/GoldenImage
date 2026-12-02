import CoreGraphics
import Foundation
@testable import GoldenImage
import Metal
import Testing

/// Timing for the CPU and GPU comparison paths on a 2 MP pair.
///
/// Off by default. Run with `GOLDENIMAGE_BENCHMARK=<output file>`; results are written there.
@Suite("Benchmark", .enabled(if: ProcessInfo.processInfo.environment["GOLDENIMAGE_BENCHMARK"] != nil))
internal struct BenchmarkTests {
    static let width = 2_048
    static let height = 1_024
    static let iterations = 5

    /// Deterministic noise so both images differ everywhere by a little.
    static func noiseImage(seed: UInt64) throws -> CGImage {
        var state = seed
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for index in pixels.indices where index % 4 != 3 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            pixels[index] = UInt8(truncatingIfNeeded: state >> 56)
        }
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try pixels.withUnsafeMutableBytes { buffer in
            try #require(CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        }
        return try #require(context.makeImage())
    }

    /// Median wall time in milliseconds. The first call is a warm-up and is not counted.
    static func measure(_ body: () throws -> Void) rethrows -> Double {
        try body()
        var samples: [Double] = []
        for _ in 0..<iterations {
            let start = ContinuousClock.now
            try body()
            let elapsed = ContinuousClock.now - start
            samples.append(Double(elapsed.components.attoseconds) / 1e15 + Double(elapsed.components.seconds) * 1e3)
        }
        return samples.sorted()[iterations / 2]
    }

    @Test func comparisonThroughput() throws {
        let outputPath = try #require(ProcessInfo.processInfo.environment["GOLDENIMAGE_BENCHMARK"])
        let device = try #require(MTLCreateSystemDefaultDevice())
        let lhs = try Self.noiseImage(seed: 1)
        let rhs = try Self.noiseImage(seed: 2)
        let lhsTexture = try makeTexture(from: lhs, device: device)
        let rhsTexture = try makeTexture(from: rhs, device: device)
        let comparison = ImageComparison()
        let lhsSRGB = try comparison.texture(from: lhs, encoding: .sRGB)
        let rhsSRGB = try comparison.texture(from: rhs, encoding: .sRGB)

        let results: [(String, Double)] = [
            ("make textures (CGImage -> MTLTexture, x2)", try Self.measure { _ = try makeTexture(from: lhs, device: device); _ = try makeTexture(from: rhs, device: device) }),
            ("PSNR CPU (CGImage)", try Self.measure { _ = try comparison.compare(lhs, rhs) }),
            ("PSNR GPU (MTLTexture)", try Self.measure { _ = try comparison.compare(lhsTexture, rhsTexture) }),
            ("difference gray CPU (CGImage)", try Self.measure { _ = try comparison.differenceImage(lhs, rhs, gain: 4) }),
            ("difference gray GPU (MTLTexture)", try Self.measure { _ = try comparison.differenceImage(lhsTexture, rhsTexture, gain: 4) }),
            ("difference color CPU (CGImage)", try Self.measure { _ = try comparison.colorDifferenceImage(lhs, rhs, gain: 4) }),
            ("difference color GPU (MTLTexture)", try Self.measure { _ = try comparison.colorDifferenceImage(lhsSRGB, rhsSRGB, gain: 4) }),
            ("LPIPS (CGImage)", try Self.measure { _ = try comparison.perceptualDistance(lhs, rhs) }),
            ("LPIPS (MTLTexture)", try Self.measure { _ = try comparison.perceptualDistance(lhsTexture, rhsTexture) })
        ]

        var report = "GoldenImage benchmark: \(Self.width)x\(Self.height), median of \(Self.iterations) runs after 1 warm-up\n"
        for (name, milliseconds) in results {
            report += name.padding(toLength: 44, withPad: " ", startingAt: 0) + String(format: "%9.2f ms\n", milliseconds)
        }
        try report.write(toFile: outputPath, atomically: true, encoding: .utf8)
    }
}
