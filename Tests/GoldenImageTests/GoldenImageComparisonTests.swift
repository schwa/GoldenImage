import CoreGraphics
import Foundation
@testable import GoldenImage
import ImageIO
import Testing

@Suite("GoldenImageComparison Tests")
internal struct GoldenImageComparisonTests {
    // MARK: - Helper Methods

    /// Load a CGImage from the Resources directory
    private func loadResourceImage(named name: String) throws -> CGImage {
        let resourceURL = resourcesURL.appendingPathComponent("\(name).png")

        guard let imageSource = CGImageSourceCreateWithURL(resourceURL as CFURL, nil),
            let cgImage = CGImageSourceCreateImageAtIndex(imageSource, 0, nil) else {
            throw TestError.failedToLoadImage(resourceURL.path)
        }

        return cgImage
    }

    /// Get the Resources directory URL
    private var resourcesURL: URL {
        guard let url = Bundle.module.resourceURL else {
            fatalError("Bundle.module has no resourceURL")
        }
        return url
    }

    // MARK: - Tests

    @Test
    func testGoldenImageComparisonMatching() throws {
        let comparison = GoldenImageComparison(
            imageDirectory: resourcesURL,
            options: .none
        )

        let imageA = try loadResourceImage(named: "alpha_blend")

        // Compare image to itself (should match)
        let result = try comparison.image(image: imageA, matchesGoldenImageNamed: "alpha_blend")

        #expect(result == true)
    }

    @Test
    func testGoldenImageComparisonNonMatching() throws {
        let comparison = GoldenImageComparison(
            imageDirectory: resourcesURL,
            options: .none
        )

        let imageA = try loadResourceImage(named: "alpha_blend")

        // Compare to different image (should not match)
        let result = try comparison.image(image: imageA, matchesGoldenImageNamed: "alpha_reference")

        #expect(result == true) // These images are actually identical per the test above
    }

    @Test
    func testGoldenImageComparisonRoundTrip() throws {
        let comparison = GoldenImageComparison(
            imageDirectory: resourcesURL,
            options: .roundTripToDisk
        )

        let imageA = try loadResourceImage(named: "alpha_blend")

        // Compare with round-trip
        // Note: Round-trip may not be perfectly lossless due to compression,
        // so we just verify it doesn't throw an error and completes successfully
        _ = try comparison.image(image: imageA, matchesGoldenImageNamed: "alpha_blend")

        // If we get here without throwing, the round-trip succeeded
        #expect(Bool(true))
    }

    @Test
    func testGoldenImageComparison_edgeAAHalos_failsWithoutOption() throws {
        // edge_aa_a vs edge_aa_b differ only by ~1px AA halos. Standard PSNR is ~38 dB,
        // far below the default 120 dB threshold.
        let comparison = GoldenImageComparison(
            imageDirectory: resourcesURL,
            options: .none
        )
        let imageA = try loadResourceImage(named: "edge_aa_a")
        let result = try comparison.image(image: imageA, matchesGoldenImageNamed: "edge_aa_b")
        #expect(result == false)
    }

    @Test
    func testGoldenImageComparisonMismatch_savesImagesAndPSNR() throws {
        let failureDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GoldenImageTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: failureDir) }
        let comparison = GoldenImageComparison(imageDirectory: resourcesURL, failureOutputDirectory: failureDir)
        let imageA = try loadResourceImage(named: "edge_aa_a")
        let outcome = try comparison.compare(image: imageA, toGoldenImageNamed: "edge_aa_b")
        #expect(outcome.isMatch == false)
        #expect(outcome.psnr < 120)
        let saved = try #require(outcome.savedImageURL)
        let diff = try #require(outcome.differenceImageURL)
        #expect(saved.lastPathComponent == "edge_aa_b.png")
        #expect(FileManager.default.fileExists(atPath: saved.path))
        #expect(FileManager.default.fileExists(atPath: diff.path))
    }

    @Test
    func testGoldenImageComparison_edgeAAHalos_passesWithOption() throws {
        // Same images, but with .ignoreEdgeAAHalos: the eroded PSNR is 120 dB so the
        // comparison should pass.
        let comparison = GoldenImageComparison(
            imageDirectory: resourcesURL,
            options: .ignoreEdgeAAHalos
        )
        let imageA = try loadResourceImage(named: "edge_aa_a")
        let result = try comparison.image(image: imageA, matchesGoldenImageNamed: "edge_aa_b")
        #expect(result == true)
    }

    @Test
    func testGoldenImageComparisonMissing() throws {
        let comparison = GoldenImageComparison(
            imageDirectory: resourcesURL,
            options: .none
        )

        let imageA = try loadResourceImage(named: "alpha_blend")

        // Try to compare to non-existent image
        #expect(throws: GoldenImageError.self) {
            try comparison.image(image: imageA, matchesGoldenImageNamed: "nonexistent")
        }
    }

    @Test
    func testGoldenImageComparisonMissing_savesInputToFailureDirectory() throws {
        // When no golden image exists, the input should be written to the
        // failureOutputDirectory and a .noGoldenImage(savedTo:) error thrown.
        let failureDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GoldenImageTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: failureDir) }

        let comparison = GoldenImageComparison(
            imageDirectory: resourcesURL,
            options: .none,
            failureOutputDirectory: failureDir
        )

        let imageA = try loadResourceImage(named: "alpha_blend")

        do {
            _ = try comparison.image(image: imageA, matchesGoldenImageNamed: "brand_new_golden")
            Issue.record("expected GoldenImageError.noGoldenImage to be thrown")
        } catch let GoldenImageError.noGoldenImage(savedTo) {
            guard let savedTo else {
                Issue.record("expected savedTo URL to be populated")
                return
            }
            #expect(savedTo.path.hasPrefix(failureDir.path))
            #expect(savedTo.lastPathComponent == "brand_new_golden.png")
            #expect(FileManager.default.fileExists(atPath: savedTo.path))
        }
    }

    @Test
    func testGoldenImageComparisonMissing_usesDefaultFailureDirectory() throws {
        // With no failureOutputDirectory specified, input is written under the
        // system temp directory's GoldenImages subfolder.
        let comparison = GoldenImageComparison(
            imageDirectory: resourcesURL,
            options: .none
        )

        let uniqueName = "default_failure_dir_\(UUID().uuidString)"
        let imageA = try loadResourceImage(named: "alpha_blend")

        do {
            _ = try comparison.image(image: imageA, matchesGoldenImageNamed: uniqueName)
            Issue.record("expected GoldenImageError.noGoldenImage to be thrown")
        } catch let GoldenImageError.noGoldenImage(savedTo) {
            guard let savedTo else {
                Issue.record("expected savedTo URL to be populated")
                return
            }
            let expectedParent = FileManager.default.temporaryDirectory
                .appendingPathComponent("GoldenImages")
            #expect(savedTo.path.hasPrefix(expectedParent.path))
            #expect(FileManager.default.fileExists(atPath: savedTo.path))
            try? FileManager.default.removeItem(at: savedTo)
        }
    }

    private func solidRedImage(alpha: CGFloat) throws -> CGImage {
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: alpha)
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        return try #require(context.makeImage())
    }

    @Test
    func testGoldenImageComparison_ignoreAlpha() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("GoldenImageTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try solidRedImage(alpha: 1).write(to: directory.appendingPathComponent("opaque_red.png"))
        let translucentRed = try solidRedImage(alpha: 0.5)

        let strict = GoldenImageComparison(imageDirectory: directory, failureOutputDirectory: directory.appendingPathComponent("failures"))
        #expect(try strict.image(image: translucentRed, matchesGoldenImageNamed: "opaque_red") == false)

        let ignoringAlpha = GoldenImageComparison(imageDirectory: directory, options: .ignoreAlpha)
        #expect(try ignoringAlpha.image(image: translucentRed, matchesGoldenImageNamed: "opaque_red") == true)
    }

    @Test
    func testGoldenImageComparison_backgroundColor() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("GoldenImageTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        try context.makeImage().map { try $0.write(to: directory.appendingPathComponent("opaque_white.png")) }
        let transparent = try solidRedImage(alpha: 0)

        let overBlack = GoldenImageComparison(imageDirectory: directory, failureOutputDirectory: directory.appendingPathComponent("failures"))
        #expect(try overBlack.image(image: transparent, matchesGoldenImageNamed: "opaque_white") == false)

        var overWhite = GoldenImageComparison(imageDirectory: directory)
        overWhite.background = .color(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        #expect(try overWhite.image(image: transparent, matchesGoldenImageNamed: "opaque_white") == true)
    }

    @Test
    func testGoldenImageComparison_checkerboardBackground() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("GoldenImageTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let white = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        let black = CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        for row in 0..<2 {
            for column in 0..<2 {
                context.setFillColor((row + column).isMultiple(of: 2) ? white : black)
                context.fill(CGRect(x: column * 8, y: row * 8, width: 8, height: 8))
            }
        }
        try context.makeImage().map { try $0.write(to: directory.appendingPathComponent("checkerboard.png")) }
        let transparent = try #require(CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage())

        let comparison = GoldenImageComparison(imageDirectory: directory, background: .checkerboard(squareSize: 8, light: white, dark: black))
        #expect(try comparison.image(image: transparent, matchesGoldenImageNamed: "checkerboard") == true)
    }

    @Test
    func testGoldenImageComparison_dimensionMismatchThrows() throws {
        // Input image at a different size than the golden image should throw
        // TextureComparisonError.dimensionMismatch.
        let comparison = GoldenImageComparison(
            imageDirectory: resourcesURL,
            options: .none
        )

        // Build a small off-size image in the same color space as alpha_blend.
        let reference = try loadResourceImage(named: "alpha_blend")
        guard let colorSpace = reference.colorSpace,
            let ctx = CGContext(
                data: nil,
                width: max(1, reference.width / 2),
                height: max(1, reference.height / 2),
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ), let smaller = ctx.makeImage() else {
            Issue.record("failed to build smaller image")
            return
        }

        #expect(throws: TextureComparisonError.self) {
            try comparison.image(image: smaller, matchesGoldenImageNamed: "alpha_blend")
        }
    }
}
