import CoreGraphics
import Foundation
@testable import GoldenImage
import Testing

/// Records an image as a golden, then compares the same image against it. This must match
/// for every pixel format, content, option set, and background.
@Suite("Golden record and compare matrix")
internal struct GoldenRecordMatrixTests {
    enum PixelFormat: CaseIterable, CustomTestStringConvertible {
        case bgra8PremultipliedFirst
        case rgba8PremultipliedLast
        case rgba8Straight
        case rgba16PremultipliedLast
        case rgbaFloatExtendedLinear
        case rgba8DisplayP3

        var testDescription: String { "\(self)" }

        var isPremultiplied: Bool { self != .rgba8Straight }
    }

    enum Content: CaseIterable, CustomTestStringConvertible {
        case opaque
        /// `opaque` with colors inverted.
        case opaqueInverted
        case semiTransparent
        /// Premultiplied color above alpha, as additive blending produces.
        case additive

        var testDescription: String { "\(self)" }
    }

    enum BackgroundKind: CaseIterable, CustomTestStringConvertible {
        case none
        case color
        case checkerboard

        var testDescription: String { "\(self)" }

        var background: GoldenImageComparison.Background? {
            switch self {
            case .none:
                nil
            case .color:
                .color(CGColor(srgbRed: 0.2, green: 0.2, blue: 0.2, alpha: 1))
            case .checkerboard:
                .checkerboard(squareSize: 4)
            }
        }
    }

    struct OptionsCase: CustomTestStringConvertible {
        var options: GoldenImageComparison.Options
        var testDescription: String

        static let all: [Self] = [
            Self(options: .none, testDescription: "none"),
            Self(options: .roundTripToDisk, testDescription: "roundTripToDisk"),
            Self(options: .ignoreAlpha, testDescription: "ignoreAlpha"),
            Self(options: [.roundTripToDisk, .ignoreAlpha], testDescription: "roundTripToDisk+ignoreAlpha")
        ]
    }

    struct Case: CustomTestStringConvertible {
        var format: PixelFormat
        var content: Content
        var options: OptionsCase
        var background: BackgroundKind

        var testDescription: String {
            "\(format.testDescription) \(content.testDescription) \(options.testDescription) \(background.testDescription)"
        }

        static var all: [Self] {
            PixelFormat.allCases.flatMap { format in
                Content.allCases.filter { format.isPremultiplied || $0 != .additive }.flatMap { content in
                    OptionsCase.all.flatMap { options in
                        BackgroundKind.allCases.map { Self(format: format, content: content, options: options, background: $0) }
                    }
                }
            }
        }
    }

    static let size = 32

    /// Premultiplied RGBA in 0...1, row-major from the top.
    static func pixel(x: Int, y: Int, content: Content) -> (Double, Double, Double, Double) {
        let red = Double(x) / Double(size - 1)
        let green = Double(y) / Double(size - 1)
        let blue = 0.5
        switch content {
        case .opaque:
            return (red, green, blue, 1)
        case .opaqueInverted:
            return (1 - red, 1 - green, 1 - blue, 1)
        case .semiTransparent:
            let alpha = Double((x * size + y) % 256) / 255
            return (red * alpha, green * alpha, blue * alpha, alpha)
        case .additive:
            let alpha = Double((x + y) % 16) / 255
            return (0.15 + red * 0.2, 0.25, 0.3, alpha)
        }
    }

    static func makeImage(format: PixelFormat, content: Content) throws -> CGImage {
        let size = size
        var values: [Double] = []
        for y in 0..<size {
            for x in 0..<size {
                let (red, green, blue, alpha) = pixel(x: x, y: y, content: content)
                if format.isPremultiplied {
                    values += [red, green, blue, alpha]
                } else {
                    values += alpha == 0 ? [0, 0, 0, 0] : [red / alpha, green / alpha, blue / alpha, alpha]
                }
            }
        }

        let data: Data
        let bitsPerComponent: Int
        let bitmapInfo: UInt32
        let colorSpaceName: CFString
        switch format {
        case .bgra8PremultipliedFirst:
            var bytes: [UInt8] = []
            for index in stride(from: 0, to: values.count, by: 4) {
                bytes += [values[index + 2], values[index + 1], values[index], values[index + 3]].map(Self.byte)
            }
            data = Data(bytes)
            bitsPerComponent = 8
            bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            colorSpaceName = CGColorSpace.sRGB
        case .rgba8PremultipliedLast, .rgba8Straight, .rgba8DisplayP3:
            data = Data(values.map(Self.byte))
            bitsPerComponent = 8
            let alphaInfo: CGImageAlphaInfo = format == .rgba8Straight ? .last : .premultipliedLast
            bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | alphaInfo.rawValue
            colorSpaceName = format == .rgba8DisplayP3 ? CGColorSpace.displayP3 : CGColorSpace.sRGB
        case .rgba16PremultipliedLast:
            let words = values.map { UInt16(($0 * 65_535).rounded()) }
            data = words.withUnsafeBufferPointer { Data(buffer: $0) }
            bitsPerComponent = 16
            bitmapInfo = CGBitmapInfo.byteOrder16Little.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            colorSpaceName = CGColorSpace.sRGB
        case .rgbaFloatExtendedLinear:
            let floats = values.map { Float($0) }
            data = floats.withUnsafeBufferPointer { Data(buffer: $0) }
            bitsPerComponent = 32
            bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGBitmapInfo.floatComponents.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            colorSpaceName = CGColorSpace.extendedLinearSRGB
        }

        let colorSpace = try #require(CGColorSpace(name: colorSpaceName))
        let provider = try #require(CGDataProvider(data: data as CFData))
        return try #require(CGImage(
            width: size,
            height: size,
            bitsPerComponent: bitsPerComponent,
            bitsPerPixel: bitsPerComponent * 4,
            bytesPerRow: size * bitsPerComponent / 2,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))
    }

    static func byte(_ value: Double) -> UInt8 {
        UInt8((min(max(value, 0), 1) * 255).rounded())
    }

    @Test(arguments: Case.all)
    func recordedGoldenMatchesSameImage(_ testCase: Case) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("GoldenRecordMatrix-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let image = try Self.makeImage(format: testCase.format, content: testCase.content)
        let comparison = GoldenImageComparison(
            imageDirectory: directory,
            options: testCase.options.options,
            // A missing golden is written here, which records it.
            failureOutputDirectory: directory,
            background: testCase.background.background
        )

        #expect(throws: GoldenImageError.self) {
            try comparison.compare(image: image, toGoldenImageNamed: "golden")
        }
        let outcome = try comparison.compare(image: image, toGoldenImageNamed: "golden")
        #expect(outcome.psnr == 120, "PSNR \(outcome.psnr)")
        #expect(outcome.isMatch)
    }

    /// A clearly different image must still fail, so the matrix above can't pass trivially.
    @Test(arguments: PixelFormat.allCases, OptionsCase.all)
    func recordedGoldenRejectsDifferentImage(format: PixelFormat, options: OptionsCase) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("GoldenRecordMatrix-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let comparison = GoldenImageComparison(
            imageDirectory: directory,
            options: options.options,
            psnrThreshold: 40,
            failureOutputDirectory: directory
        )

        #expect(throws: GoldenImageError.self) {
            try comparison.compare(image: try Self.makeImage(format: format, content: .opaque), toGoldenImageNamed: "golden")
        }
        let different = try Self.makeImage(format: format, content: .opaqueInverted)
        let outcome = try comparison.compare(image: different, toGoldenImageNamed: "golden")
        #expect(!outcome.isMatch, "PSNR \(outcome.psnr)")
        #expect(outcome.savedImageURL != nil)
        #expect(outcome.differenceImageURL != nil)
    }
}
