import ArgumentParser
import CoreGraphics
import Foundation
import GoldenImage
import ImageIO
import UniformTypeIdentifiers

@main
internal struct GoldenImageCLI: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "golden-image-compare",
        abstract: "Compare two images by PSNR (and optionally LPIPS), and optionally write a difference image"
    )

    @Argument(help: "Path to the first image")
    var image1: String

    @Argument(help: "Path to the second image")
    var image2: String

    enum MatchMode: String, ExpressibleByArgument, CaseIterable {
        /// Standard PSNR must meet the threshold.
        case psnr
        /// Edge-aware (eroded) PSNR must meet the threshold. Ignores 1px AA halos along shape edges.
        case eroded
    }

    @Option(name: [.long, .customShort("m")], help: "Which PSNR variant to use when deciding a match: psnr (default) or eroded (edge-aware, ignores 1px AA halos).")
    var matchMode: MatchMode = .psnr

    @Option(name: .long, help: "PSNR threshold (in dB) for declaring a match. Defaults to 120 (identical or nearly identical).")
    var threshold: Double = 120.0

    @Option(name: .long, help: "Erosion kernel radius in pixels for edge-aware (eroded) comparison. 1 = 3×3 (suppresses 1px halos, default), 2 = 5×5 (suppresses 2px halos), etc.")
    var erosionRadius: Int = 1

    @Flag(name: .long, help: "Also print the LPIPS perceptual distance (AlexNet; 0 = identical, lower is closer). Does not affect the match result.")
    var lpips: Bool = false

    @Flag(name: [.long, .customShort("p")], help: "Open a window showing image A, image B, and the difference image. macOS only.")
    var preview: Bool = false

    @Option(name: .long, help: "Gain (multiplier) applied to the difference image to exaggerate subtle diffs. 1.0 = unmodified. Used for --diff-output and as the preview's starting value.")
    var diffGain: Double = 1.0

    @Option(name: .long, help: "Write a difference image to this path (format from the extension; PNG if none).")
    var diffOutput: String?

    @Option(name: .long, help: "Difference image style: color (per-channel |A-B| × gain, default), gray (RGBA distance), or eroded (gray with edge halos removed).")
    var diffStyle: DiffStyle = .color

    func run() throws {
        guard let cgImage1 = loadImage(at: image1) else {
            throw ValidationError("Failed to load image at: \(image1)")
        }

        guard let cgImage2 = loadImage(at: image2) else {
            throw ValidationError("Failed to load image at: \(image2)")
        }

        guard erosionRadius >= 1 else {
            throw ValidationError("--erosion-radius must be >= 1")
        }

        guard diffGain > 0 else {
            throw ValidationError("--diff-gain must be > 0")
        }

        let comparison = ImageComparison(erosionRadius: erosionRadius)
        let result = try comparison.compare(cgImage1, cgImage2)

        if result.psnr >= 120.0 {
            print("PSNR: 120.00 dB (images are identical or nearly identical)")
        } else {
            print("PSNR: \(result.psnr)")
        }

        if let erodedPSNR = result.erodedPSNR {
            let kernel = 2 * erosionRadius + 1
            let suffix = "(edge-aware: \(kernel)×\(kernel) erosion, suppressing up to \(erosionRadius)px halos)"
            if erodedPSNR >= 120.0 {
                print("Eroded PSNR: 120.00 dB \(suffix)")
            } else {
                print("Eroded PSNR: \(erodedPSNR) \(suffix)")
            }
        }

        if lpips {
            let distance = try comparison.perceptualDistance(cgImage1, cgImage2)
            print("LPIPS: \(distance.formatted(.number.precision(.fractionLength(4))))")
        }

        if let diffOutput {
            let url = URL(fileURLWithPath: diffOutput)
            try writeImage(diffStyle.image(comparison, cgImage1, cgImage2, gain: diffGain), to: url)
            print("Diff (\(diffStyle.rawValue), gain \(diffGain)×): \(url.path)")
        }

        let psnrPasses = result.psnr >= threshold
        let erodedPasses = (result.erodedPSNR ?? 0) >= threshold

        let matched: Bool
        switch matchMode {
        case .psnr:
            matched = psnrPasses
        case .eroded:
            matched = erodedPasses
        }

        if matched {
            print("MATCH (threshold \(threshold) dB, mode \(matchMode.rawValue))")
        } else {
            print("NO MATCH (threshold \(threshold) dB, mode \(matchMode.rawValue))")
        }

        if preview {
            #if os(macOS)
            MainActor.assumeIsolated {
                PreviewWindow.show(
                    imageA: cgImage1,
                    imageB: cgImage2,
                    result: result,
                    titles: (URL(fileURLWithPath: image1).lastPathComponent, URL(fileURLWithPath: image2).lastPathComponent),
                    diff: .init(erosionRadius: erosionRadius, gain: diffGain, style: diffStyle)
                )
            }
            #else
            print("--preview is only supported on macOS")
            #endif
        }

        if !matched {
            throw ExitCode.failure
        }
    }

    func writeImage(_ image: CGImage, to url: URL) throws {
        let type = UTType(filenameExtension: url.pathExtension) ?? .png
        let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)
        if let destination {
            CGImageDestinationAddImage(destination, image, nil)
        }
        guard let destination, CGImageDestinationFinalize(destination) else {
            throw ValidationError("Failed to write diff image to: \(url.path)")
        }
    }

    func loadImage(at path: String) -> CGImage? {
        let url = URL(fileURLWithPath: path)
        guard let imageSource = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(imageSource, 0, nil)
    }
}
