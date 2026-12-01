import CoreGraphics
import CoreImage
import Foundation
@testable import GoldenImage
import ImageIO
import Testing
import UniformTypeIdentifiers

// Applies known changes to one image and checks how PSNR, eroded PSNR, and LPIPS respond.
@Suite("Controlled perturbations")
internal struct PerturbationTests {
    struct Scores: CustomStringConvertible {
        var psnr: Double
        var erodedPSNR: Double
        var lpips: Double

        var description: String {
            "psnr \(psnr), eroded \(erodedPSNR), lpips \(lpips)"
        }
    }

    let base: Bitmap

    init() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Resources/edge_aa_a.png")
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        base = try Bitmap(try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)))
    }

    private func scores(_ modified: CGImage) throws -> Scores {
        let comparison = ImageComparison()
        let original = try base.image()
        let result = try comparison.compare(original, modified)
        return Scores(psnr: result.psnr, erodedPSNR: try #require(result.erodedPSNR), lpips: try comparison.perceptualDistance(original, modified))
    }

    private func scores(_ change: (inout Bitmap) -> Void) throws -> Scores {
        var bitmap = base
        change(&bitmap)
        return try scores(bitmap.image())
    }

    private func expectIncreasingDamage(_ series: [Scores], sourceLocation: SourceLocation = #_sourceLocation) {
        for (weaker, stronger) in zip(series, series.dropFirst()) {
            #expect(stronger.psnr < weaker.psnr, "\(weaker) -> \(stronger)", sourceLocation: sourceLocation)
            #expect(stronger.lpips > weaker.lpips, "\(weaker) -> \(stronger)", sourceLocation: sourceLocation)
        }
    }

    @Test
    func unchangedCopyIsIdentical() throws {
        let result = try scores(base.image())
        #expect(result.psnr == 120)
        #expect(result.lpips == 0)
    }

    @Test
    func singleFlippedPixel() throws {
        let result = try scores { $0.invert(x: 300, y: 300) }
        #expect(result.psnr < 120)
        #expect(result.psnr > 50)
        #expect(result.erodedPSNR == 120)
        #expect(result.lpips < 0.01)
    }

    @Test
    func scatteredFlippedPixels() throws {
        let single = try scores { $0.invert(x: 300, y: 300) }
        let scattered = try scores { bitmap in
            for index in 0..<20 {
                bitmap.invert(x: 15 + index * 29, y: 20 + (index * 97) % 560)
            }
        }
        #expect(scattered.psnr < single.psnr)
        #expect(scattered.erodedPSNR == 120)
        #expect(scattered.lpips > single.lpips)
    }

    @Test
    func uniformColorShiftSurvivesErosion() throws {
        // Red is 255 everywhere in this image, so shift green.
        let result = try scores { $0.offset(channel: 1, by: -12) }
        #expect(result.psnr < 50)
        // The whole image changes, so erosion removes nothing.
        #expect(abs(result.erodedPSNR - result.psnr) < 0.5)
    }

    @Test
    func brightnessShiftsAreGraded() throws {
        let series = try [4, 12, 32].map { amount in
            try scores { bitmap in
                for channel in 0..<3 {
                    bitmap.offset(channel: channel, by: amount)
                }
            }
        }
        expectIncreasingDamage(series)
    }

    @Test
    func thinLineIsErodedAway() throws {
        var bitmap = base
        let result = try scores(bitmap.drawing { context in
            context.setStrokeColor(red: 1, green: 0, blue: 0, alpha: 1)
            context.setLineWidth(1)
            context.setShouldAntialias(false)
            context.move(to: CGPoint(x: 50.5, y: 100.5))
            context.addLine(to: CGPoint(x: 550.5, y: 100.5))
            context.strokePath()
        })
        #expect(result.psnr < 40)
        #expect(result.erodedPSNR == 120)
        #expect(result.lpips > 0.001)
    }

    @Test
    func thickLineSurvivesErosion() throws {
        var bitmap = base
        let result = try scores(bitmap.drawing { context in
            context.setStrokeColor(red: 1, green: 0, blue: 0, alpha: 1)
            context.setLineWidth(8)
            context.move(to: CGPoint(x: 50, y: 100))
            context.addLine(to: CGPoint(x: 550, y: 100))
            context.strokePath()
        })
        #expect(result.erodedPSNR < 40)
    }

    @Test
    func onePixelTranslation() throws {
        let result = try scores(base.translated(x: 1, y: 0))
        #expect(result.psnr < 40)
        // Differences sit along edges, so erosion hides most of them.
        #expect(result.erodedPSNR > result.psnr + 10)
        #expect(result.lpips > 0)
    }

    @Test
    func blurIsGraded() throws {
        let series = try [0.5, 1.5, 4].map { try scores(base.blurred(radius: $0)) }
        expectIncreasingDamage(series)
    }

    @Test
    func noiseIsGraded() throws {
        let series = try [2, 8, 32].map { amplitude in
            try scores { $0.addNoise(amplitude: amplitude, seed: 1) }
        }
        expectIncreasingDamage(series)
        // Noise is per-pixel, but dense enough that erosion keeps most of it.
        #expect(series[2].erodedPSNR < 40)
    }

    @Test
    func jpegQualityIsGraded() throws {
        let series = try [0.95, 0.6, 0.1].map { try scores(base.jpegRoundTrip(quality: $0)) }
        expectIncreasingDamage(series)
    }

    @Test
    func resizeRoundTripIsGraded() throws {
        let series = try [0.75, 0.5, 0.25].map { try scores(base.resizeRoundTrip(scale: $0, quality: .high)) }
        expectIncreasingDamage(series)
    }

    @Test
    func resizeFiltersAllDifferFromOriginal() throws {
        for quality in [CGInterpolationQuality.none, .low, .high] {
            let result = try scores(base.resizeRoundTrip(scale: 0.5, quality: quality))
            #expect(result.psnr < 40, "quality \(quality.rawValue): \(result)")
            #expect(result.lpips > 0.001, "quality \(quality.rawValue): \(result)")
        }
    }

    @Test
    func alphaFadeIsGraded() throws {
        let series = try [0.95, 0.8, 0.5].map { alpha in
            try scores { $0.scaleAlpha(by: alpha) }
        }
        expectIncreasingDamage(series)
    }
}

// Premultiplied RGBA8 in sRGB, so every variant shares one color space.
internal struct Bitmap {
    let width: Int
    let height: Int
    var pixels: [UInt8]

    private static let colorSpace: CGColorSpace = {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            fatalError("sRGB color space unavailable")
        }
        return colorSpace
    }()
    private static let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue

    init(_ image: CGImage, offsetX: CGFloat = 0, offsetY: CGFloat = 0) throws {
        width = image.width
        height = image.height
        pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = try #require(CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: Self.colorSpace, bitmapInfo: Self.bitmapInfo))
        context.draw(image, in: CGRect(x: offsetX, y: offsetY, width: CGFloat(width), height: CGFloat(height)))
    }

    func image() throws -> CGImage {
        var copy = pixels
        let context = try #require(CGContext(data: &copy, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: Self.colorSpace, bitmapInfo: Self.bitmapInfo))
        return try #require(context.makeImage())
    }

    mutating func invert(x: Int, y: Int) {
        let index = (y * width + x) * 4
        let alpha = pixels[index + 3]
        for channel in 0..<3 {
            pixels[index + channel] = alpha &- pixels[index + channel]
        }
    }

    mutating func offset(channel: Int, by amount: Int) {
        for index in stride(from: channel, to: pixels.count, by: 4) {
            let alpha = Int(pixels[index - channel + 3])
            pixels[index] = UInt8(clamping: min(max(Int(pixels[index]) + amount, 0), alpha))
        }
    }

    mutating func scaleAlpha(by factor: Double) {
        pixels = pixels.map { UInt8((Double($0) * factor).rounded()) }
    }

    mutating func addNoise(amplitude: Int, seed: UInt64) {
        var state = seed
        for index in pixels.indices where index % 4 != 3 {
            // Deterministic LCG.
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let noise = Int(state >> 33) % (2 * amplitude + 1) - amplitude
            let alpha = Int(pixels[index - index % 4 + 3])
            pixels[index] = UInt8(clamping: min(max(Int(pixels[index]) + noise, 0), alpha))
        }
    }

    mutating func drawing(_ draw: (CGContext) -> Void) throws -> CGImage {
        let context = try #require(CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: Self.colorSpace, bitmapInfo: Self.bitmapInfo))
        draw(context)
        return try image()
    }

    func translated(x: CGFloat, y: CGFloat) throws -> CGImage {
        try Self(image(), offsetX: x, offsetY: y).image()
    }

    func blurred(radius: Double) throws -> CGImage {
        let input = CIImage(cgImage: try image())
        let output = input.clampedToExtent().applyingGaussianBlur(sigma: radius).cropped(to: input.extent)
        let context = CIContext(options: [.workingColorSpace: Self.colorSpace])
        let rendered = try #require(context.createCGImage(output, from: input.extent, format: .RGBA8, colorSpace: Self.colorSpace))
        return try Self(rendered).image()
    }

    // Downscale by `scale`, then upscale back to the original size.
    func resizeRoundTrip(scale: Double, quality: CGInterpolationQuality) throws -> CGImage {
        let smallWidth = Int(Double(width) * scale)
        let smallHeight = Int(Double(height) * scale)
        let small = try #require(CGContext(data: nil, width: smallWidth, height: smallHeight, bitsPerComponent: 8, bytesPerRow: 0, space: Self.colorSpace, bitmapInfo: Self.bitmapInfo))
        small.interpolationQuality = quality
        small.draw(try image(), in: CGRect(x: 0, y: 0, width: smallWidth, height: smallHeight))
        var result = Self(width: width, height: height)
        let large = try #require(CGContext(data: &result.pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: Self.colorSpace, bitmapInfo: Self.bitmapInfo))
        large.interpolationQuality = quality
        large.draw(try #require(small.makeImage()), in: CGRect(x: 0, y: 0, width: width, height: height))
        return try result.image()
    }

    private init(width: Int, height: Int) {
        self.width = width
        self.height = height
        pixels = [UInt8](repeating: 0, count: width * height * 4)
    }

    func jpegRoundTrip(quality: Double) throws -> CGImage {
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try image(), [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        let source = try #require(CGImageSourceCreateWithData(data, nil))
        return try Self(try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))).image()
    }
}
