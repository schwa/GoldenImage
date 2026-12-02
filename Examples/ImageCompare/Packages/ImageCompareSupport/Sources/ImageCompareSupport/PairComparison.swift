import CoreGraphics
import Foundation
import ImageIO
import Metal

public enum ImageCompareError: Error, LocalizedError {
    case unreadableImage(URL)
    case sizeMismatch(CGSize, CGSize)

    public var errorDescription: String? {
        switch self {
        case .unreadableImage(let url):
            "Cannot read image \(url.lastPathComponent)."
        case let .sizeMismatch(lhs, rhs):
            "Image sizes differ: \(Int(lhs.width))×\(Int(lhs.height)) and \(Int(rhs.width))×\(Int(rhs.height))."
        }
    }
}

public struct Scores: Hashable, Sendable {
    public var psnr: Double
    /// `nil` when LPIPS cannot run (for example, images smaller than 31 pixels).
    public var lpips: Double?

    public init(psnr: Double, lpips: Double?) {
        self.psnr = psnr
        self.lpips = lpips
    }
}

public enum PairComparison {
    public static func loadImage(at url: URL) throws -> CGImage {
        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing {
                url.stopAccessingSecurityScopedResource()
            }
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw ImageCompareError.unreadableImage(url)
        }
        return image
    }

    /// Runs on the GPU. Images are converted into a common color space on upload, so inputs with
    /// different color spaces compare.
    public static func scores(_ lhs: CGImage, _ rhs: CGImage) throws -> Scores {
        try checkSizes(lhs, rhs)
        let comparison = ImageComparison()
        let psnr = try comparison.compare(comparison.texture(from: lhs), comparison.texture(from: rhs)).psnr
        // The CGImage overload uploads 8-bit sRGB, which LPIPS expects, and runs on the GPU.
        let lpips = try? comparison.perceptualDistance(lhs, rhs)
        return Scores(psnr: psnr, lpips: lpips)
    }

    private static func checkSizes(_ lhs: CGImage, _ rhs: CGImage) throws {
        guard lhs.width == rhs.width, lhs.height == rhs.height else {
            throw ImageCompareError.sizeMismatch(CGSize(width: lhs.width, height: lhs.height), CGSize(width: rhs.width, height: rhs.height))
        }
    }

    public enum DifferenceStyle: String, CaseIterable, Sendable {
        /// One intensity per pixel: the RGBA distance.
        case gray = "Gray"
        /// Per-channel `|A - B|`, so the hue shows which channels differ.
        case color = "Color"
    }

    /// Runs on the GPU. To redraw with other gains, use `PreparedPair` so the textures upload once.
    public static func differenceImage(_ lhs: CGImage, _ rhs: CGImage, gain: Double, style: DifferenceStyle = .gray) throws -> CGImage {
        try PreparedPair(lhs, rhs).differenceImage(gain: gain, style: style)
    }

    /// Two images uploaded to the GPU once, for repeated difference images.
    public struct PreparedPair: @unchecked Sendable {
        // MTLTextures are only read after creation.
        private let linear: (MTLTexture, MTLTexture)
        /// Color differences work on the files' 8-bit sRGB values, like a browser's difference blend.
        private let sRGB: (MTLTexture, MTLTexture)

        public init(_ lhs: CGImage, _ rhs: CGImage) throws {
            try PairComparison.checkSizes(lhs, rhs)
            let comparison = ImageComparison()
            linear = (try comparison.texture(from: lhs), try comparison.texture(from: rhs))
            sRGB = (try comparison.texture(from: lhs, encoding: .sRGB), try comparison.texture(from: rhs, encoding: .sRGB))
        }

        public func differenceImage(gain: Double, style: DifferenceStyle) throws -> CGImage {
            switch style {
            case .gray:
                try ImageComparison().differenceImage(linear.0, linear.1, gain: gain)
            case .color:
                try ImageComparison().colorDifferenceImage(sRGB.0, sRGB.1, gain: gain)
            }
        }
    }
}

public extension Scores {
    static func formatPSNR(_ psnr: Double) -> String {
        psnr >= 120 ? "identical" : String(format: "%.2f dB", psnr)
    }

    static func formatLPIPS(_ lpips: Double?) -> String {
        lpips.map { String(format: "%.4f", $0) } ?? "n/a"
    }
}
