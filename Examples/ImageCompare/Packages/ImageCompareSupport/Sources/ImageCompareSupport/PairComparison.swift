import CoreGraphics
import Foundation
import ImageIO

public enum ImageCompareError: Error, LocalizedError {
    case unreadableImage(URL)
    case sizeMismatch(CGSize, CGSize)
    case failedToConvert

    public var errorDescription: String? {
        switch self {
        case .unreadableImage(let url):
            "Cannot read image \(url.lastPathComponent)."
        case let .sizeMismatch(lhs, rhs):
            "Image sizes differ: \(Int(lhs.width))×\(Int(lhs.height)) and \(Int(rhs.width))×\(Int(rhs.height))."
        case .failedToConvert:
            "Cannot convert image to sRGB."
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

    /// Both images are converted to 8-bit sRGB first, so inputs with different color spaces compare.
    public static func scores(_ lhs: CGImage, _ rhs: CGImage) throws -> Scores {
        guard lhs.width == rhs.width, lhs.height == rhs.height else {
            throw ImageCompareError.sizeMismatch(CGSize(width: lhs.width, height: lhs.height), CGSize(width: rhs.width, height: rhs.height))
        }
        let lhs = try sRGB(lhs)
        let rhs = try sRGB(rhs)
        let comparison = ImageComparison()
        let psnr = try comparison.compare(lhs, rhs).psnr
        let lpips = try? comparison.perceptualDistance(lhs, rhs)
        return Scores(psnr: psnr, lpips: lpips)
    }

    public enum DifferenceStyle: String, CaseIterable, Sendable {
        /// One intensity per pixel: the RGBA distance.
        case gray = "Gray"
        /// Per-channel `|A - B|`, so the hue shows which channels differ.
        case color = "Color"
    }

    public static func differenceImage(_ lhs: CGImage, _ rhs: CGImage, gain: Double, style: DifferenceStyle = .gray) throws -> CGImage {
        let lhs = try sRGB(lhs)
        let rhs = try sRGB(rhs)
        return switch style {
        case .gray:
            try ImageComparison().differenceImage(lhs, rhs, gain: gain)
        case .color:
            try ImageComparison().colorDifferenceImage(lhs, rhs, gain: gain)
        }
    }

    static func sRGB(_ image: CGImage) throws -> CGImage {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ImageCompareError.failedToConvert
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let result = context.makeImage() else {
            throw ImageCompareError.failedToConvert
        }
        return result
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
