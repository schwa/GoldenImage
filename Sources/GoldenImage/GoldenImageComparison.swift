import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct GoldenImageComparison {
    public struct Options: OptionSet, Sendable {
        public let rawValue: Int

        public init(rawValue: Int) {
            self.rawValue = rawValue
        }

        public static let none = Self([])

        // If set then we save our input image to disk first then compare via url
        public static let roundTripToDisk = Self(rawValue: 1 << 0)

        // If set, alpha is ignored: colors are unpremultiplied and compared as opaque
        public static let ignoreAlpha = Self(rawValue: 1 << 1)

        /// If set, the match also passes when the edge-aware (eroded) PSNR meets
        /// `psnrThreshold`, even if standard PSNR does not. Useful when the
        /// rasterizer being tested is known to produce ±1px anti-aliasing
        /// differences along shape edges. See `ImageComparison.Result.erodedPSNR`
        /// for caveats around 1px-wide features.
        public static let ignoreEdgeAAHalos = Self(rawValue: 1 << 2)
    }

    /// What transparent pixels are composited over before comparing.
    public enum Background {
        case color(CGColor)
        /// Squares alternate starting with `light` at the bottom-left corner.
        case checkerboard(squareSize: Int = 8, light: CGColor = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1), dark: CGColor = CGColor(srgbRed: 0.8, green: 0.8, blue: 0.8, alpha: 1))
    }

    public var imageDirectory: URL
    /// When set, both images are composited over this background before comparing.
    /// When `nil`, transparent pixels behave as if composited over black.
    public var background: Background?
    public var options: Options
    /// PSNR threshold for considering images as matching.
    /// Default is 120 dB (identical or nearly identical).
    /// Use lower values (e.g., 40 dB) for tests with text/fonts that may vary slightly.
    public var psnrThreshold: Double
    /// Directory where images are written when no golden image exists for a test.
    /// When `nil`, defaults to `<temporaryDirectory>/GoldenImages`.
    public var failureOutputDirectory: URL?

    public init(
        imageDirectory: URL,
        options: Options = .none,
        psnrThreshold: Double = 120.0,
        failureOutputDirectory: URL? = nil,
        background: Background? = nil
    ) {
        self.background = background
        self.imageDirectory = imageDirectory
        self.options = options
        self.psnrThreshold = psnrThreshold
        self.failureOutputDirectory = failureOutputDirectory
    }

    public struct Outcome: Sendable {
        public var psnr: Double
        public var erodedPSNR: Double?
        public var isMatch: Bool
        /// Set on mismatch: where the rendered image was written.
        public var savedImageURL: URL?
        /// Set on mismatch: where the difference image was written.
        public var differenceImageURL: URL?
    }

    private var outputDirectory: URL {
        failureOutputDirectory ?? FileManager.default.temporaryDirectory.appendingPathComponent("GoldenImages")
    }

    public func image(image: CGImage, matchesGoldenImageNamed name: String) throws -> Bool {
        try compare(image: image, toGoldenImageNamed: name).isMatch
    }

    public func compare(image: CGImage, toGoldenImageNamed name: String) throws -> Outcome {
        // Find golden image in the directory
        let goldenImageURL = FileManager.default.url(ofDirectory: imageDirectory, named: name, conformingTo: .image)

        func normalize(_ image: CGImage) throws -> CGImage {
            try unwrap(image.copy(colorSpace: ColorSpaces.extendedLinearSRGB), GoldenImageError.failedToNormalizeImage)
        }

        // If no golden image exists, always save the input image for manual copying
        guard let goldenImageURL else {
            let tempURL = outputDirectory.appendingPathComponent("\(name).png")

            // Create directory if needed
            try FileManager.default.createDirectory(at: tempURL.deletingLastPathComponent(), withIntermediateDirectories: true)

            // Normalize to extended linear sRGB before saving
            try normalize(image).write(to: tempURL)

            throw GoldenImageError.noGoldenImage(savedTo: tempURL)
        }

        let goldenImage = try Self.decodeImage(Data(contentsOf: goldenImageURL))

        // Normalize both images to extended linear sRGB for consistent comparison
        let normalizedInput = try normalize(image)
        var normalizedGolden = try normalize(goldenImage)

        // Validate dimensions match
        guard normalizedInput.width == normalizedGolden.width,
            normalizedInput.height == normalizedGolden.height else {
            throw TextureComparisonError.dimensionMismatch
        }

        // Handle roundTripToDisk option - save normalized input and reload it
        var comparisonImage: CGImage
        if options.contains(.roundTripToDisk) {
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("GoldenImageRoundTrip-\(UUID()).png")

            try normalizedInput.write(to: tempURL)
            defer { try? FileManager.default.removeItem(at: tempURL) }

            // PNG may lose the extended-range flag.
            comparisonImage = try normalize(Self.decodeImage(Data(contentsOf: tempURL)))
        } else {
            // Goldens are stored as PNG, which holds straight alpha. Encode the input the same
            // way so semi-transparent pixels round the same as in the golden.
            comparisonImage = try normalize(Self.decodeImage(Self.pngData(normalizedInput)))
        }

        if options.contains(.ignoreAlpha) {
            comparisonImage = try Self.removingAlpha(comparisonImage)
            normalizedGolden = try Self.removingAlpha(normalizedGolden)
        }
        if let background {
            comparisonImage = try Self.composite(comparisonImage, over: background)
            normalizedGolden = try Self.composite(normalizedGolden, over: background)
        }

        let result = try ImageComparison().compare(comparisonImage, normalizedGolden)

        let isMatch = result.psnr >= psnrThreshold
            || (options.contains(.ignoreEdgeAAHalos) && result.erodedPSNR.map { $0 >= psnrThreshold } == true)
        var outcome = Outcome(psnr: result.psnr, erodedPSNR: result.erodedPSNR, isMatch: isMatch)
        if !isMatch {
            try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
            let savedURL = outputDirectory.appendingPathComponent("\(name).png")
            try normalizedInput.write(to: savedURL)
            outcome.savedImageURL = savedURL
            let diffURL = outputDirectory.appendingPathComponent("\(name)-diff.png")
            try ImageComparison().differenceImage(comparisonImage, normalizedGolden).write(to: diffURL)
            outcome.differenceImageURL = diffURL
        }
        return outcome
    }

    private static func pngData(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        let destination = try unwrap(CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil), GoldenImageError.failedToNormalizeImage)
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw GoldenImageError.failedToNormalizeImage
        }
        return data as Data
    }

    /// Decodes now, so the result does not depend on the file staying on disk.
    private static func decodeImage(_ data: Data) throws -> CGImage {
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        return try unwrap(CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, options) }, GoldenImageError.noGoldenImage(savedTo: nil))
    }

    /// Opaque float RGBA image in extended linear sRGB.
    private static func composite(_ image: CGImage, over background: Background) throws -> CGImage {
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGBitmapInfo.floatComponents.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let context = try unwrap(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 32, bytesPerRow: 0, space: ColorSpaces.extendedLinearSRGB, bitmapInfo: bitmapInfo))
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        switch background {
        case .color(let color):
            context.setFillColor(color)
            context.fill(bounds)
        case let .checkerboard(squareSize, light, dark):
            precondition(squareSize > 0, "squareSize must be > 0")
            context.setFillColor(light)
            context.fill(bounds)
            context.setFillColor(dark)
            for y in stride(from: 0, to: image.height, by: squareSize) {
                for x in stride(from: 0, to: image.width, by: squareSize) where !(x / squareSize + y / squareSize).isMultiple(of: 2) {
                    context.fill(CGRect(x: x, y: y, width: squareSize, height: squareSize))
                }
            }
        }
        context.draw(image, in: bounds)
        return try unwrap(context.makeImage(), GoldenImageError.failedToNormalizeImage)
    }

    /// Unpremultiplied color with alpha forced to 1, as float RGBA in extended linear sRGB.
    private static func removingAlpha(_ image: CGImage) throws -> CGImage {
        let opaque = CIImage(cgImage: image).unpremultiplyingAlpha().settingAlphaOne(in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let context = CIContext(options: [.workingColorSpace: ColorSpaces.extendedLinearSRGB])
        return try unwrap(context.createCGImage(opaque, from: opaque.extent, format: .RGBAf, colorSpace: ColorSpaces.extendedLinearSRGB), GoldenImageError.failedToNormalizeImage)
    }
}

public enum GoldenImageError: Error {
    case noGoldenImage(savedTo: URL?)
    case failedToCreateColorSpace
    case failedToNormalizeImage
}
