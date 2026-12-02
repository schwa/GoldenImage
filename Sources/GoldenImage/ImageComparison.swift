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

    /// Create a color difference image: per-channel `|A - B| * gain` in sRGB, clamped to 1.
    /// Black means identical; the hue shows which channels differ.
    func colorDifferenceImage(_ lhs: CGImage, _ rhs: CGImage, gain: Double = 1.0) throws -> CGImage {
        try CPUCompare(erosionRadius: erosionRadius).colorDifferenceImage(lhs, rhs, gain: gain)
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
        try TextureCompare.shared.get().perceptualDistance(lhs, rhs)
    }

    func perceptualDistance(_ lhs: URL, _ rhs: URL) throws -> Double {
        try perceptualDistance(loadImage(at: lhs), loadImage(at: rhs))
    }
}

public extension ImageComparison {
    @MainActor
    func compare(_ lhs: Image, _ rhs: Image, erosionRadius: Int? = nil) throws -> Result {
        try compare(unwrap(ImageRenderer(content: lhs).cgImage), unwrap(ImageRenderer(content: rhs).cgImage), erosionRadius: erosionRadius)
    }
}

private func loadImage(at url: URL) throws -> CGImage {
    try unwrap(CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
}

private func cgImage(_ image: CIImage) throws -> CGImage {
    try unwrap(CIContext().createCGImage(image, from: image.extent))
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
        try compare(cgImage(lhs), cgImage(rhs), erosionRadius: erosionRadius)
    }

    /// Create a grayscale difference image between two CIImages.
    func differenceImage(_ lhs: CIImage, _ rhs: CIImage, gain: Double = 1.0) throws -> CGImage {
        try differenceImage(cgImage(lhs), cgImage(rhs), gain: gain)
    }
}

/// What the 8-bit values of a comparison texture hold.
public enum TextureEncoding: Sendable {
    /// Linear sRGB, the values PSNR compares. Use for `compare` and `differenceImage`.
    case linear
    /// sRGB-encoded, like the image file. Use for `colorDifferenceImage` and `perceptualDistance`,
    /// which work on sRGB values; with these textures their defaults are correct.
    case sRGB
}

public extension ImageComparison {
    /// A premultiplied `rgba8Unorm` texture for the GPU comparison APIs, on the device they use.
    ///
    /// `.linear` holds the same values the CPU path compares, so `compare` on two of these matches
    /// `compare` on the CGImages. `.sRGB` holds the image's 8-bit sRGB values exactly.
    func texture(from image: CGImage, encoding: TextureEncoding = .linear) throws -> MTLTexture {
        let textureCompare = try TextureCompare.shared.get()
        return switch encoding {
        case .linear:
            try makeTexture(from: image, device: textureCompare.device)
        case .sRGB:
            try textureCompare.sRGBTexture(image)
        }
    }

    /// Compare two textures on the GPU. Both must have the same size and pixel format.
    /// Float pixel formats are compared as HDR (peak 1.0); others with peak 255.
    func compare(_ lhs: MTLTexture, _ rhs: MTLTexture, erosionRadius: Int? = nil) throws -> Result {
        let detailed = try TextureCompare.shared.get().compare(lhs, rhs, erosionRadius: erosionRadius ?? self.erosionRadius)
        return Result(psnr: detailed.psnr, erodedPSNR: detailed.erodedPSNR)
    }

    func differenceImage(_ lhs: MTLTexture, _ rhs: MTLTexture, gain: Double = 1.0) throws -> CGImage {
        try TextureCompare.shared.get().differenceImage(lhs, rhs, erosionRadius: nil, gain: gain)
    }

    func erodedDifferenceImage(_ lhs: MTLTexture, _ rhs: MTLTexture, erosionRadius: Int? = nil, gain: Double = 1.0) throws -> CGImage {
        try TextureCompare.shared.get().differenceImage(lhs, rhs, erosionRadius: erosionRadius ?? self.erosionRadius, gain: gain)
    }

    /// Color difference on the GPU: per-channel `|A - B| * gain` in sRGB, clamped. Black means
    /// identical. Alpha is ignored.
    /// - Parameter isLinear: Whether texture values are linear and need sRGB encoding first. When
    ///   `nil`, `_srgb` and float formats count as linear. For textures from `texture(from:)`, use
    ///   `encoding: .sRGB` and leave this `nil`.
    func colorDifferenceImage(_ lhs: MTLTexture, _ rhs: MTLTexture, gain: Double = 1.0, isLinear: Bool? = nil) throws -> CGImage {
        try TextureCompare.shared.get().colorDifferenceImage(lhs, rhs, gain: gain, isLinear: isLinear)
    }

    /// LPIPS distance between two textures. RGB is used as stored; alpha is ignored.
    /// - Parameter isLinear: Whether the values read from the texture are linear and need
    ///   sRGB encoding. When `nil`, `_srgb` and float formats count as linear and other
    ///   formats as already sRGB-encoded.
    func perceptualDistance(_ lhs: MTLTexture, _ rhs: MTLTexture, isLinear: Bool? = nil) throws -> Double {
        try TextureCompare.shared.get().perceptualDistance(lhs, rhs, isLinear: isLinear)
    }
}
