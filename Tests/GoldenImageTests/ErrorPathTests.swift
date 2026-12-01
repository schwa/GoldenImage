import CoreGraphics
import CoreImage
import Foundation
@testable import GoldenImage
import ImageIO
import Metal
import Testing

@Suite("Error and edge paths")
internal struct ErrorPathTests {
    private func makeImage(width: Int, height: Int, colorSpace: CGColorSpace? = CGColorSpace(name: CGColorSpace.sRGB), draw: ((CGContext) -> Void)? = nil) throws -> CGImage {
        let space = try #require(colorSpace)
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        draw?(context)
        return try #require(context.makeImage())
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "GoldenImageTests-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: - CPU

    @Test
    func erodedDifferenceImageClearsBorderPixels() throws {
        let lhs = try makeImage(width: 16, height: 16)
        // Every pixel differs: erosion keeps the interior and clears the 1px border.
        let rhs = try makeImage(width: 16, height: 16) { context in
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        }
        let eroded = try ImageComparison().erodedDifferenceImage(lhs, rhs)
        let data = try #require(eroded.dataProvider?.data as Data?)
        let bytesPerRow = eroded.bytesPerRow
        #expect(data[0] == 0)
        #expect(data[15] == 0)
        #expect(data[15 * bytesPerRow + 8] == 0)
        #expect(data[8 * bytesPerRow + 8] > 0)
    }

    @Test
    func sdrDimensionMismatchThrows() throws {
        #expect(throws: TextureComparisonError.self) {
            try ImageComparison().compare(makeImage(width: 4, height: 4), makeImage(width: 5, height: 4))
        }
    }

    @Test
    func colorDifferenceImageIsPerChannelTimesGain() throws {
        // Blue (0, 0, 255) vs (10, 0, 245): diff (10, 0, 10), times 4 = (40, 0, 40).
        let lhs = try makeImage(width: 4, height: 4)
        let rhs = try makeImage(width: 4, height: 4) { context in
            context.setFillColor(red: 10 / 255, green: 0, blue: 245 / 255, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        let diff = try ImageComparison().colorDifferenceImage(lhs, rhs, gain: 4)
        let data = try #require(diff.dataProvider?.data as Data?)
        #expect(Array(data.prefix(3)) == [40, 0, 40])
        let identical = try #require(ImageComparison().colorDifferenceImage(lhs, lhs, gain: 64).dataProvider?.data as Data?)
        #expect(identical.enumerated().allSatisfy { $0.offset % 4 == 3 || $0.element == 0 })
        #expect(throws: TextureComparisonError.self) {
            try ImageComparison().colorDifferenceImage(lhs, makeImage(width: 5, height: 4))
        }
    }

    @Test
    func hdrColorSpaceMismatchThrows() throws {
        let floatInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGBitmapInfo.floatComponents.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        func floatImage(_ name: CFString) throws -> CGImage {
            let space = try #require(CGColorSpace(name: name))
            let context = try #require(CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 32, bytesPerRow: 0, space: space, bitmapInfo: floatInfo))
            return try #require(context.makeImage())
        }
        let lhs = try floatImage(CGColorSpace.extendedLinearSRGB)
        let rhs = try floatImage(CGColorSpace.extendedLinearDisplayP3)
        #expect(CPUCompare.isHDR(lhs))
        #expect(throws: TextureComparisonError.self) {
            try ImageComparison().compare(lhs, rhs)
        }
    }

    @Test
    func extendedColorSpaceCountsAsHDR() throws {
        // 8-bit contexts can't use extended color spaces, so retag an 8-bit image.
        let extended = try #require(CGColorSpace(name: CGColorSpace.extendedSRGB))
        let image = try #require(makeImage(width: 4, height: 4).copy(colorSpace: extended))
        #expect(CPUCompare.isHDR(image))
        #expect(try !CPUCompare.isHDR(makeImage(width: 4, height: 4)))
    }

    // MARK: - CIImage

    @Test
    func infiniteCIImageThrows() throws {
        let infinite = CIImage(color: .red)
        let finite = CIImage(cgImage: try makeImage(width: 4, height: 4))
        #expect(throws: TextureComparisonError.self) {
            try ImageComparison().compare(infinite, finite)
        }
        #expect(throws: TextureComparisonError.self) {
            try ImageComparison().compare(finite, infinite)
        }
        #expect(throws: TextureComparisonError.self) {
            try ImageComparison().differenceImage(infinite, finite)
        }
        #expect(throws: TextureComparisonError.self) {
            try ImageComparison().differenceImage(finite, infinite)
        }
    }

    // MARK: - LPIPS

    @Test
    func perceptualDistanceDimensionMismatchThrows() throws {
        #expect(throws: TextureComparisonError.self) {
            try ImageComparison().perceptualDistance(makeImage(width: 32, height: 32), makeImage(width: 40, height: 32))
        }
    }

    @Test
    func perceptualDistanceTinyTexturesThrow() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let texture = try makeTexture(from: makeImage(width: 16, height: 16), device: device)
        #expect(throws: LPIPSError.self) {
            try ImageComparison().perceptualDistance(texture, texture)
        }
    }

    @Test
    func srgbTexturesAreTreatedAsLinear() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let lhs = try makeImage(width: 64, height: 64)
        let rhs = try makeImage(width: 64, height: 64) { context in
            context.setFillColor(red: 1, green: 1, blue: 0, alpha: 1)
            context.fill(CGRect(x: 16, y: 16, width: 32, height: 32))
        }
        func srgbTexture(_ image: CGImage) throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm_srgb, width: image.width, height: image.height, mipmapped: false)
            descriptor.usage = [.shaderRead]
            let texture = try #require(device.makeTexture(descriptor: descriptor))
            let data = try #require(image.dataProvider?.data as Data?)
            let bytes = [UInt8](data)
            texture.replace(region: MTLRegionMake2D(0, 0, image.width, image.height), mipmapLevel: 0, withBytes: bytes, bytesPerRow: image.bytesPerRow)
            return texture
        }
        // The stored bytes are sRGB, so the automatic guess must round-trip them to the CGImage result.
        let gpu = try ImageComparison().perceptualDistance(srgbTexture(lhs), srgbTexture(rhs))
        let cpu = try ImageComparison().perceptualDistance(lhs, rhs)
        #expect(abs(gpu - cpu) < cpu * 0.05, "gpu \(gpu), cpu \(cpu)")
    }

    // MARK: - Golden images

    @Test
    func optionsAreIndependentBits() {
        let all: [GoldenImageComparison.Options] = [.roundTripToDisk, .ignoreAlpha, .copyToTemp, .ignoreEdgeAAHalos]
        for option in all {
            #expect(option.rawValue.nonzeroBitCount == 1)
        }
        #expect(Set(all.map(\.rawValue)).count == all.count)
        #expect(!GoldenImageComparison.Options([.roundTripToDisk, .ignoreAlpha]).contains(.copyToTemp))
    }

    @Test
    func unreadableGoldenImageThrows() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("not a png".utf8).write(to: directory.appending(path: "broken.png"))
        let comparison = GoldenImageComparison(imageDirectory: directory, failureOutputDirectory: directory)
        #expect {
            try comparison.compare(image: makeImage(width: 4, height: 4), toGoldenImageNamed: "broken")
        } throws: { error in
            guard case GoldenImageError.noGoldenImage(savedTo: nil) = error else {
                return false
            }
            return true
        }
    }

    @Test
    func nonImageFileWithGoldenNameIsIgnored() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("notes".utf8).write(to: directory.appending(path: "golden.txt"))
        let comparison = GoldenImageComparison(imageDirectory: directory, failureOutputDirectory: directory)
        #expect {
            try comparison.compare(image: makeImage(width: 4, height: 4), toGoldenImageNamed: "golden")
        } throws: { error in
            guard case GoldenImageError.noGoldenImage(savedTo: .some) = error else {
                return false
            }
            return true
        }
    }

    @Test
    func missingGoldenDirectorySavesImage() throws {
        let output = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: output) }
        let comparison = GoldenImageComparison(imageDirectory: output.appending(path: "does-not-exist"), failureOutputDirectory: output)
        #expect(throws: GoldenImageError.self) {
            try comparison.compare(image: makeImage(width: 4, height: 4), toGoldenImageNamed: "anything")
        }
        #expect(FileManager.default.fileExists(atPath: output.appending(path: "anything.png").path))
    }

    @Test
    func writingWithoutExtensionDefaultsToPNG() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "image")
        try makeImage(width: 4, height: 4).write(to: url)
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        #expect(CGImageSourceGetType(source) as String? == "public.png")
    }

    @Test
    func writingToUnwritablePathThrows() throws {
        let image = try makeImage(width: 4, height: 4)
        #expect(throws: (any Error).self) {
            try image.write(to: URL(fileURLWithPath: "/nonexistent-\(UUID())/image.png"))
        }
    }
}
