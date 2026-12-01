import CoreGraphics
import Foundation

internal struct CPUCompare: Sendable {
    /// Radius (in pixels) of the morphological erosion kernel. Kernel size is
    /// `(2 * erosionRadius + 1)` square. Defaults to 1 (3×3 kernel).
    var erosionRadius: Int = 1

    /// Detailed PSNR result from a CPU comparison.
    struct DetailedResult {
        /// Standard PSNR, in dB (capped at 120).
        var psnr: Double
        /// Edge-aware PSNR, in dB (capped at 120). See `ImageComparison.Result.erodedPSNR`.
        var erodedPSNR: Double
    }

    /// Create a grayscale difference image between two CGImages.
    /// Each pixel's intensity represents the normalized difference (0 = identical, 1 = max difference).
    /// - Parameters:
    ///   - eroded: If true, apply a `(2r+1)×(2r+1)` morphological erosion to the difference
    ///     map (where `r` is `erosionRadius`) so thin differences (such as AA halos along
    ///     edges) are suppressed.
    ///   - gain: Multiplier applied to the normalized per-pixel difference before clamping
    ///     to `[0, 1]`. Use values >1 to exaggerate very subtle differences.
    /// - Throws: TextureComparisonError if images have mismatched dimensions or color spaces
    func differenceImage(_ lhs: CGImage, _ rhs: CGImage, eroded: Bool = false, gain: Double = 1.0) throws -> CGImage {
        precondition(gain > 0, "gain must be > 0")
        try Self.validateSDR(lhs, rhs)
        let errors = try Self.squaredErrors(Pixels.rgba8(lhs, colorSpace: ColorSpaces.linearSRGB), Pixels.rgba8(rhs, colorSpace: ColorSpaces.linearSRGB))
        return try Self.differenceImage(squaredErrors: errors, width: lhs.width, peak: 255, erosionRadius: eroded ? erosionRadius : nil, gain: gain)
    }

    /// Per-channel `|A - B| * gain` in sRGB, clamped. Black means identical; the hue shows which
    /// channels differ. Both images are drawn into sRGB (composited over black), so their color
    /// spaces may differ.
    func colorDifferenceImage(_ lhs: CGImage, _ rhs: CGImage, gain: Double) throws -> CGImage {
        precondition(gain > 0, "gain must be > 0")
        guard lhs.width == rhs.width, lhs.height == rhs.height else {
            throw TextureComparisonError.dimensionMismatch
        }
        let lhsPixels = try Pixels.rgba8(lhs, colorSpace: ColorSpaces.sRGB)
        let rhsPixels = try Pixels.rgba8(rhs, colorSpace: ColorSpaces.sRGB)
        let output = zip(lhsPixels, rhsPixels).map { lhsValue, rhsValue in
            UInt8(min(Double(abs(Int(lhsValue) - Int(rhsValue))) * gain, 255).rounded())
        }
        return try Pixels.rgbImage(output, width: lhs.width, height: lhs.height)
    }

    /// Grayscale difference image from per-pixel summed squared RGBA errors. Intensity is the
    /// Euclidean RGBA distance divided by its maximum (`2 * peak`), times `gain`, clamped to 1.
    /// With `erosionRadius`, any pixel with a zero neighbor inside the kernel is zeroed; border
    /// pixels within the radius count as having one.
    static func differenceImage(squaredErrors: [Double], width: Int, peak: Double, erosionRadius: Int?, gain: Double) throws -> CGImage {
        let height = squaredErrors.count / width
        let maxDistance = 2 * peak
        var grayscalePixels = squaredErrors.map { UInt8(min(sqrt($0) / maxDistance * gain, 1.0) * 255.0) }
        if let erosionRadius {
            let source = grayscalePixels
            for y in 0..<height {
                for x in 0..<width where source[y * width + x] != 0 && hasZeroNeighbor(source, x: x, y: y, width: width, radius: erosionRadius) {
                    grayscalePixels[y * width + x] = 0
                }
            }
        }
        return try Pixels.grayImage(grayscalePixels, width: width, height: height)
    }

    /// True if any pixel in the `(2r+1)×(2r+1)` neighborhood is zero. Pixels within `radius`
    /// of the border count as having a zero neighbor (conservative).
    private static func hasZeroNeighbor<Value: Numeric>(_ values: [Value], x: Int, y: Int, width: Int, radius: Int) -> Bool {
        let height = values.count / width
        if x < radius || y < radius || x >= width - radius || y >= height - radius {
            return true
        }
        for dy in -radius...radius {
            for dx in -radius...radius where values[(y + dy) * width + (x + dx)] == 0 {
                return true
            }
        }
        return false
    }

    /// Sum of error-map values that survive `(2r+1)×(2r+1)` morphological erosion.
    static func erodeErrorMap(_ errorMap: [Double], width: Int, height: Int, radius: Int) -> Double {
        var erodedSum = 0.0
        for y in 0..<height {
            for x in 0..<width where errorMap[y * width + x] != 0 && !hasZeroNeighbor(errorMap, x: x, y: y, width: width, radius: radius) {
                erodedSum += errorMap[y * width + x]
            }
        }
        return erodedSum
    }

    /// PSNR in dB, capped at 120 (ImageMagick's value for identical images).
    static func psnr(mse: Double, peak: Double) -> Double {
        mse == 0 ? 120.0 : min(20.0 * log10(peak / sqrt(mse)), 120.0)
    }

    /// Per-pixel sum of squared RGBA differences.
    static func squaredErrors<Component: BinaryInteger>(_ lhs: [Component], _ rhs: [Component]) -> [Double] {
        squaredErrors(lhs.map(Double.init), rhs.map(Double.init))
    }

    static func squaredErrors(_ lhs: [Float], _ rhs: [Float]) -> [Double] {
        squaredErrors(lhs.map(Double.init), rhs.map(Double.init))
    }

    private static func squaredErrors(_ lhs: [Double], _ rhs: [Double]) -> [Double] {
        stride(from: 0, to: lhs.count, by: 4).map { index in
            (0..<4).reduce(0.0) { sum, channel in
                let diff = lhs[index + channel] - rhs[index + channel]
                return sum + diff * diff
            }
        }
    }

    /// Returns true if the image has float components or a high-bit-depth representation
    /// that warrants an HDR comparison path.
    static func isHDR(_ image: CGImage) -> Bool {
        if image.bitmapInfo.contains(.floatComponents) || image.bitsPerComponent > 8 {
            return true
        }
        // Extended-range color spaces imply HDR-capable content even at 8-bit.
        if let colorSpace = image.colorSpace, CGColorSpaceUsesExtendedRange(colorSpace) {
            return true
        }
        return false
    }

    /// Compare two CGImages on the CPU and return both standard and edge-aware PSNR.
    ///
    /// The edge-aware variant applies a morphological erosion to the per-pixel squared-error
    /// map before averaging, suppressing thin anti-aliasing halos while keeping solid error.
    ///
    /// Uses an HDR path (32-bit float, extended linear sRGB, peak 1.0) when either input has
    /// float components, >8bpc, or an extended-range color space. Otherwise uses 8-bit linear
    /// sRGB with peak 255.
    func compareDetailed(_ lhs: CGImage, _ rhs: CGImage) throws -> DetailedResult {
        guard lhs.width == rhs.width, lhs.height == rhs.height else {
            throw TextureComparisonError.dimensionMismatch
        }
        let errors: [Double]
        let peak: Double
        if Self.isHDR(lhs) || Self.isHDR(rhs) {
            errors = try Self.squaredErrors(Pixels.rgbaFloat(lhs), Pixels.rgbaFloat(rhs))
            peak = 1.0
        } else {
            try Self.validateSDR(lhs, rhs)
            errors = try Self.squaredErrors(Pixels.rgba8(lhs, colorSpace: ColorSpaces.linearSRGB), Pixels.rgba8(rhs, colorSpace: ColorSpaces.linearSRGB))
            peak = 255.0
        }
        let divisor = Double(errors.count * 4)
        let erodedSum = Self.erodeErrorMap(errors, width: lhs.width, height: lhs.height, radius: erosionRadius)
        return DetailedResult(psnr: Self.psnr(mse: errors.reduce(0, +) / divisor, peak: peak), erodedPSNR: Self.psnr(mse: erodedSum / divisor, peak: peak))
    }

    private static func validateSDR(_ lhs: CGImage, _ rhs: CGImage) throws {
        guard lhs.width == rhs.width, lhs.height == rhs.height else {
            throw TextureComparisonError.dimensionMismatch
        }
        let lhsColorSpace = try unwrap(lhs.colorSpace)
        let rhsColorSpace = try unwrap(rhs.colorSpace)
        guard lhsColorSpace == rhsColorSpace else {
            throw TextureComparisonError.colorSpaceMismatch(lhs: lhsColorSpace, rhs: rhsColorSpace)
        }
    }
}
