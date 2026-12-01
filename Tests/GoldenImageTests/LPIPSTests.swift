import CoreGraphics
import Foundation
@testable import GoldenImage
import Testing

@Suite("LPIPS")
internal struct LPIPSTests {
    private func resourceURL(named name: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appending(path: "Resources/\(name).png")
    }

    private func distance(_ lhs: String, _ rhs: String) throws -> Double {
        try ImageComparison().perceptualDistance(resourceURL(named: lhs), resourceURL(named: rhs))
    }

    @Test
    func identicalImagesScoreZero() throws {
        #expect(try distance("edge_aa_a", "edge_aa_a") == 0)
    }

    // Reference values from `Scripts/export_lpips_weights.py reference`.
    @Test(arguments: [
        ("edge_aa_b", 0.012271),
        ("edge_aa_a_blurred", 0.066087)
    ])
    func matchesPythonReference(other: String, expected: Double) throws {
        let value = try distance("edge_aa_a", other)
        #expect(abs(value - expected) < expected * 0.02, "got \(value), expected \(expected)")
    }

    @Test
    func rejectsMalformedWeights() {
        #expect(throws: LPIPSError.self) {
            try LPIPS.parseWeights(Data(count: 1_000))
        }
    }

    @Test
    func rejectsTinyImages() throws {
        let context = try #require(CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try #require(context.makeImage())
        #expect(throws: LPIPSError.self) {
            try ImageComparison().perceptualDistance(image, image)
        }
    }
}
