import CoreGraphics
import Foundation
@testable import GoldenImage
import ImageIO
import Metal
import Testing

@Suite("MTLTexture parity with CPU")
internal struct GPUParityTests {
    let device: MTLDevice

    init() throws {
        device = try #require(MTLCreateSystemDefaultDevice())
    }

    private func image(named name: String) throws -> CGImage {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Resources/\(name).png")
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    private func texturePair() throws -> (CGImage, CGImage, MTLTexture, MTLTexture) {
        let lhs = try image(named: "edge_aa_a")
        let rhs = try image(named: "edge_aa_b")
        return (lhs, rhs, try makeTexture(from: lhs, device: device), try makeTexture(from: rhs, device: device))
    }

    private func floatTexture(width: Int, height: Int, pixel: SIMD4<Float>) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead]
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        let pixels = [SIMD4<Float>](repeating: pixel, count: width * height)
        texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: pixels, bytesPerRow: width * MemoryLayout<SIMD4<Float>>.stride)
        return texture
    }

    private func bytes(of image: CGImage) throws -> [UInt8] {
        let data = try #require(image.dataProvider?.data as Data?)
        return [UInt8](data)
    }

    @Test
    func erodedPSNRMatchesCPU() throws {
        let (lhs, rhs, textureA, textureB) = try texturePair()
        let cpu = try ImageComparison().compare(lhs, rhs)
        let gpu = try ImageComparison().compare(textureA, textureB)
        let cpuEroded = try #require(cpu.erodedPSNR)
        let gpuEroded = try #require(gpu.erodedPSNR)
        #expect(abs(cpu.psnr - gpu.psnr) < 0.01)
        #expect(abs(cpuEroded - gpuEroded) < 0.01)
        #expect(gpuEroded > gpu.psnr)
    }

    @Test
    func erodedPSNRMatchesCPUWithLargerRadius() throws {
        let (lhs, rhs, textureA, textureB) = try texturePair()
        let cpu = try ImageComparison().compare(lhs, rhs, erosionRadius: 2)
        let gpu = try ImageComparison().compare(textureA, textureB, erosionRadius: 2)
        #expect(abs(try #require(cpu.erodedPSNR) - #require(gpu.erodedPSNR)) < 0.01)
    }

    @Test
    func publicTexturesMatchCPU() throws {
        let lhs = try image(named: "edge_aa_a")
        let rhs = try image(named: "edge_aa_b")
        let comparison = ImageComparison()
        let textureA = try comparison.texture(from: lhs)
        let textureB = try comparison.texture(from: rhs)
        #expect(abs(try comparison.compare(lhs, rhs).psnr - comparison.compare(textureA, textureB).psnr) < 0.01)
        let cpuLPIPS = try comparison.perceptualDistance(lhs, rhs)
        let gpuLPIPS = try comparison.perceptualDistance(textureA, textureB, isLinear: true)
        #expect(abs(cpuLPIPS - gpuLPIPS) < 0.01)
    }

    @Test
    func floatTexturesUseHDRPeak() throws {
        let textureA = try floatTexture(width: 8, height: 8, pixel: [0.5, 0.5, 0.5, 1])
        let textureB = try floatTexture(width: 8, height: 8, pixel: [0.6, 0.5, 0.5, 1])
        let result = try ImageComparison().compare(textureA, textureB)
        // Per-pixel MSE is 0.01 / 4, so PSNR = 20 * log10(1 / 0.05).
        #expect(abs(result.psnr - 20 * log10(1 / 0.05)) < 0.01)
    }

    @Test
    func overbrightFloatDifferenceIsMeasured() throws {
        let textureA = try floatTexture(width: 8, height: 8, pixel: [4, 4, 4, 1])
        let textureB = try floatTexture(width: 8, height: 8, pixel: [2, 2, 2, 1])
        #expect(try ImageComparison().compare(textureA, textureB).psnr < 0)
    }

    @Test
    func differenceImagesMatchCPU() throws {
        let (lhs, rhs, textureA, textureB) = try texturePair()
        let comparison = ImageComparison()
        // GPU errors are float, CPU errors double, so quantization can differ by one step.
        func maxDifference(_ gpu: CGImage, _ cpu: CGImage) throws -> Int {
            try zip(bytes(of: gpu), bytes(of: cpu)).map { abs(Int($0) - Int($1)) }.max() ?? 0
        }
        #expect(try maxDifference(comparison.differenceImage(textureA, textureB, gain: 8), comparison.differenceImage(lhs, rhs, gain: 8)) <= 1)
        #expect(try maxDifference(comparison.erodedDifferenceImage(textureA, textureB, gain: 8), comparison.erodedDifferenceImage(lhs, rhs, gain: 8)) <= 1)
    }

    @Test
    func colorDifferenceMatchesCPU() throws {
        let lhs = try image(named: "edge_aa_a")
        let rhs = try image(named: "edge_aa_b")
        let comparison = ImageComparison()
        let gpu = try comparison.colorDifferenceImage(comparison.texture(from: lhs), comparison.texture(from: rhs), gain: 4, isLinear: true)
        let cpu = try comparison.colorDifferenceImage(lhs, rhs, gain: 4)
        // The GPU reads 8-bit linear and re-encodes to sRGB. Near black one linear step is ~13 sRGB
        // levels, so a few dark pixels land several levels off; on average they agree closely.
        // Alpha is skipped in both images (and stored differently), so compare RGB only.
        let differences = try zip(bytes(of: gpu), bytes(of: cpu)).enumerated().filter { $0.offset % 4 != 3 }.map { abs(Int($0.element.0) - Int($0.element.1)) }
        let mean = Double(differences.reduce(0, +)) / Double(differences.count)
        #expect(mean < 0.5)
        #expect(differences.max() ?? 0 <= 8 * 4)
    }

    @Test
    func pixelFormatMismatchThrows() throws {
        let textureA = try floatTexture(width: 8, height: 8, pixel: [0, 0, 0, 1])
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 8, height: 8, mipmapped: false)
        let textureB = try #require(device.makeTexture(descriptor: descriptor))
        #expect(throws: TextureComparisonError.self) {
            try ImageComparison().compare(textureA, textureB)
        }
    }

    @Test
    func perceptualDistanceMatchesCPU() throws {
        let (lhs, rhs, textureA, textureB) = try texturePair()
        let cpu = try ImageComparison().perceptualDistance(lhs, rhs)
        // makeTexture stores linear values in an rgba8Unorm texture.
        let gpu = try ImageComparison().perceptualDistance(textureA, textureB, isLinear: true)
        #expect(abs(cpu - gpu) < cpu * 0.1, "cpu \(cpu), gpu \(gpu)")
        #expect(try ImageComparison().perceptualDistance(textureA, textureA, isLinear: true) == 0)
    }
}
