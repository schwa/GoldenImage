import CoreGraphics
import CoreImage
import Foundation
import Metal
import SwiftUI

public struct ImageComparison: Sendable {
    /// Radius (in pixels) of the morphological erosion kernel used for the
    /// edge-aware (`erodedPSNR`) and `erodedDifferenceImage` paths. The kernel
    /// is a `(2r+1) × (2r+1)` square minimum filter.
    ///
    /// - `1` (default): 3×3 kernel — suppresses 1px AA halos.
    /// - `2`: 5×5 kernel — suppresses 2px-wide differences (more aggressive;
    ///   will also erase 2pt strokes and other thin features).
    ///
    /// Larger values increase coverage of edge artifacts but also discard more
    /// genuine thin features. See `Result.erodedPSNR` for the trade-offs.
    public var erosionRadius: Int

    public init(erosionRadius: Int = 1) {
        precondition(erosionRadius >= 1, "erosionRadius must be >= 1")
        self.erosionRadius = erosionRadius
    }

    public struct Result: Hashable, Sendable {
        public var psnr: Double

        /// Edge-aware PSNR that ignores thin (single-pixel) differences such as
        /// anti-aliasing halos along shape edges.
        ///
        /// Computed by applying a `(2r+1)×(2r+1)` morphological erosion (minimum filter)
        /// to the per-pixel squared-error map before averaging — where `r` is
        /// `ImageComparison.erosionRadius` (default 1). Any error pixel with a
        /// zero-error neighbor inside the kernel is zeroed out. Solid regions of
        /// error survive.
        ///
        /// `nil` when the underlying comparison path does not support it.
        ///
        /// **Caveat:** the erosion kernel cannot distinguish a genuine thin feature
        /// (e.g. a 1pt stroke, a hairline, an isolated pixel-art detail) from an
        /// anti-aliasing halo — both will be erased. Increasing the radius widens
        /// the kernel and erases correspondingly thicker features.
        /// Empirically, strokes ≥3pt are preserved within ~3 dB of `psnr`, 2pt
        /// strokes inflate by ~5 dB, and 1pt strokes can vanish entirely (jumping
        /// to 120 dB). Treat `psnr` as the primary signal and `erodedPSNR` as a
        /// secondary check answering "does the difference survive edge erosion?".
        /// A large gap between the two means the differences are concentrated at
        /// edges; a small gap means the differences are solid/interior.
        public var erodedPSNR: Double?

        public init(psnr: Double, erodedPSNR: Double? = nil) {
            self.psnr = psnr
            self.erodedPSNR = erodedPSNR
        }

        public var isMatch: Bool {
            psnr >= 120.0
        }

        /// Edge-aware variant of `isMatch`: true when the eroded PSNR meets the
        /// match threshold, even if standard PSNR does not.
        ///
        /// Useful for tests where the actual and expected images are functionally
        /// identical but differ along anti-aliased edges (e.g. comparing two
        /// rasterizers of the same vector artwork). See `erodedPSNR` for the
        /// caveats around 1px-wide features.
        ///
        /// Returns `false` when `erodedPSNR` is `nil`.
        public var isMatchIgnoringEdges: Bool {
            (erodedPSNR ?? 0) >= 120.0
        }
    }
}

public extension ImageComparison {
    /// Compare two images and return both standard and edge-aware PSNR.
    /// - Parameters:
    ///   - lhs: First image to compare.
    ///   - rhs: Second image to compare.
    ///   - erosionRadius: Per-call override for the erosion kernel radius used to
    ///     compute `Result.erodedPSNR`. When `nil` (default), uses `self.erosionRadius`.
    func compare(_ lhs: CGImage, _ rhs: CGImage, erosionRadius: Int? = nil) throws -> Result {
        let cpuCompare = CPUCompare(erosionRadius: erosionRadius ?? self.erosionRadius)
        let detailed = try cpuCompare.compareDetailed(lhs, rhs)
        return Result(psnr: detailed.psnr, erodedPSNR: detailed.erodedPSNR)
    }

    /// Create a grayscale difference image between two images.
    /// Each pixel's intensity represents the normalized difference where 0 (black) means identical
    /// and 1 (white) means maximum difference.
    /// - Parameters:
    ///   - lhs: First image to compare
    ///   - rhs: Second image to compare
    ///   - gain: Multiplier applied to the normalized per-pixel difference before clamping
    ///     to `[0, 1]`. Use values >1 to exaggerate very subtle differences (e.g. `gain: 32`
    ///     makes a 1/255 channel diff fully visible). Defaults to 1.0 (no amplification).
    /// - Returns: A grayscale CGImage showing per-pixel differences
    func differenceImage(_ lhs: CGImage, _ rhs: CGImage, gain: Double = 1.0) throws -> CGImage {
        let cpuCompare = CPUCompare(erosionRadius: erosionRadius)
        return try cpuCompare.differenceImage(lhs, rhs, gain: gain)
    }

    /// Create a grayscale difference image between two images with a morphological
    /// erosion applied, so thin differences (e.g. AA halos along shape edges) are
    /// suppressed. The erosion kernel size is `(2r+1)` square.
    /// Companion to `erodedPSNR`.
    /// - Parameters:
    ///   - lhs: First image to compare.
    ///   - rhs: Second image to compare.
    ///   - erosionRadius: Per-call override for the erosion kernel radius. When
    ///     `nil` (default), uses `self.erosionRadius`.
    func erodedDifferenceImage(_ lhs: CGImage, _ rhs: CGImage, erosionRadius: Int? = nil, gain: Double = 1.0) throws -> CGImage {
        let cpuCompare = CPUCompare(erosionRadius: erosionRadius ?? self.erosionRadius)
        return try cpuCompare.differenceImage(lhs, rhs, eroded: true, gain: gain)
    }
}

public extension ImageComparison {
    /// LPIPS (AlexNet, v0.1) perceptual distance. 0 means identical; lower is closer.
    ///
    /// Images are read as sRGB and composited over black. Both sides must be at least 31 pixels.
    func perceptualDistance(_ lhs: CGImage, _ rhs: CGImage) throws -> Double {
        try LPIPS.shared.get().distance(lhs, rhs)
    }

    func perceptualDistance(_ lhs: URL, _ rhs: URL) throws -> Double {
        try perceptualDistance(loadImage(at: lhs), loadImage(at: rhs))
    }
}

public extension ImageComparison {
    @MainActor
    func compare(_ lhs: Image, _ rhs: Image, erosionRadius: Int? = nil) throws -> Result {
        let renderer1 = ImageRenderer(content: lhs)
        let renderer2 = ImageRenderer(content: rhs)

        guard let lhsImage = renderer1.cgImage else {
            throw TextureComparisonError.failedToCreateTexture
        }

        guard let rhsImage = renderer2.cgImage else {
            throw TextureComparisonError.failedToCreateTexture
        }

        return try compare(lhsImage, rhsImage, erosionRadius: erosionRadius)
    }
}

private func loadImage(at url: URL) throws -> CGImage {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
        let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        throw TextureComparisonError.failedToCreateTexture
    }
    return image
}

public extension ImageComparison {
    func compare(_ lhs: URL, _ rhs: URL, erosionRadius: Int? = nil) throws -> Result {
        try compare(loadImage(at: lhs), loadImage(at: rhs), erosionRadius: erosionRadius)
    }

    /// Create a grayscale difference image between two images at the given URLs.
    func differenceImage(_ lhs: URL, _ rhs: URL, gain: Double = 1.0) throws -> CGImage {
        try differenceImage(loadImage(at: lhs), loadImage(at: rhs), gain: gain)
    }
}

public extension ImageComparison {
    func compare(_ lhs: CIImage, _ rhs: CIImage, erosionRadius: Int? = nil) throws -> Result {
        let context = CIContext()

        guard let lhsImage = context.createCGImage(lhs, from: lhs.extent) else {
            throw TextureComparisonError.failedToCreateTexture
        }

        guard let rhsImage = context.createCGImage(rhs, from: rhs.extent) else {
            throw TextureComparisonError.failedToCreateTexture
        }

        return try compare(lhsImage, rhsImage, erosionRadius: erosionRadius)
    }

    /// Create a grayscale difference image between two CIImages.
    func differenceImage(_ lhs: CIImage, _ rhs: CIImage, gain: Double = 1.0) throws -> CGImage {
        let context = CIContext()

        guard let lhsImage = context.createCGImage(lhs, from: lhs.extent) else {
            throw TextureComparisonError.failedToCreateTexture
        }

        guard let rhsImage = context.createCGImage(rhs, from: rhs.extent) else {
            throw TextureComparisonError.failedToCreateTexture
        }

        return try differenceImage(lhsImage, rhsImage, gain: gain)
    }
}

public extension ImageComparison {
    /// Compare two textures on the GPU. Both must have the same size and pixel format.
    /// Float pixel formats are compared as HDR (peak 1.0); others with peak 255.
    func compare(_ lhs: MTLTexture, _ rhs: MTLTexture, erosionRadius: Int? = nil) throws -> Result {
        let detailed = try TextureCompare.shared.compare(lhs, rhs, erosionRadius: erosionRadius ?? self.erosionRadius)
        return Result(psnr: detailed.psnr, erodedPSNR: detailed.erodedPSNR)
    }

    func differenceImage(_ lhs: MTLTexture, _ rhs: MTLTexture, gain: Double = 1.0) throws -> CGImage {
        try TextureCompare.shared.differenceImage(lhs, rhs, erosionRadius: nil, gain: gain)
    }

    func erodedDifferenceImage(_ lhs: MTLTexture, _ rhs: MTLTexture, erosionRadius: Int? = nil, gain: Double = 1.0) throws -> CGImage {
        try TextureCompare.shared.differenceImage(lhs, rhs, erosionRadius: erosionRadius ?? self.erosionRadius, gain: gain)
    }

    /// LPIPS distance between two textures. RGB is used as stored; alpha is ignored.
    /// - Parameter isLinear: Whether the values read from the texture are linear and need
    ///   sRGB encoding. When `nil`, `_srgb` and float formats count as linear and other
    ///   formats as already sRGB-encoded.
    func perceptualDistance(_ lhs: MTLTexture, _ rhs: MTLTexture, isLinear: Bool? = nil) throws -> Double {
        try TextureCompare.shared.perceptualDistance(lhs, rhs, isLinear: isLinear)
    }
}
