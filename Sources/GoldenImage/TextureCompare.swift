import CoreGraphics
import CoreImage
import Foundation
import Metal
import MetalKit

/// Errors that can occur during texture comparison operations.
internal enum TextureComparisonError: Error {
    /// Failed to create or load texture from image.
    case failedToCreateTexture
    case failedToCreateBuffer
    case failedToCreateCommandBuffer
    /// Textures must have identical dimensions to compare.
    case dimensionMismatch
    /// Images have different color spaces and cannot be compared.
    case colorSpaceMismatch(lhs: CGColorSpace, rhs: CGColorSpace)
    case metalUnavailable
    case missingShader(String)
    /// Textures have different pixel formats and cannot be compared.
    case pixelFormatMismatch(lhs: MTLPixelFormat, rhs: MTLPixelFormat)
}

internal final class TextureCompare: Sendable {
    static let shared = Result { try TextureCompare() }

    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    let psnrPipelineState: MTLComputePipelineState
    let lpipsInputPipelineState: MTLComputePipelineState

    private init() throws {
        let device = try unwrap(_MTLCreateSystemDefaultDevice(), TextureComparisonError.metalUnavailable)
        self.device = device
        commandQueue = try unwrap(device.makeCommandQueue(), TextureComparisonError.failedToCreateCommandBuffer)
        let library = try device.makeDefaultLibrary(bundle: Bundle.module)
        func makePipeline(_ name: String) throws -> MTLComputePipelineState {
            try device.makeComputePipelineState(function: unwrap(library.makeFunction(name: name), TextureComparisonError.missingShader(name)))
        }
        psnrPipelineState = try makePipeline("calculateSquaredDifferences")
        lpipsInputPipelineState = try makePipeline("makeLPIPSInput")
    }

    /// Float formats compare with peak 1.0 (HDR); everything else with peak 255.
    static func peak(for pixelFormat: MTLPixelFormat) -> Double {
        isFloat(pixelFormat) ? 1.0 : 255.0
    }

    static func isFloat(_ pixelFormat: MTLPixelFormat) -> Bool {
        switch pixelFormat {
        case .r16Float, .rg16Float, .rgba16Float, .r32Float, .rg32Float, .rgba32Float, .rg11b10Float, .rgb9e5Float:
            return true
        default:
            return false
        }
    }

    static func isSRGB(_ pixelFormat: MTLPixelFormat) -> Bool {
        switch pixelFormat {
        case .rgba8Unorm_srgb, .bgra8Unorm_srgb, .r8Unorm_srgb, .rg8Unorm_srgb:
            return true
        default:
            return false
        }
    }

    private func validate(_ textureA: MTLTexture, _ textureB: MTLTexture) throws {
        guard textureA.width == textureB.width, textureA.height == textureB.height else {
            throw TextureComparisonError.dimensionMismatch
        }
        guard textureA.pixelFormat == textureB.pixelFormat else {
            throw TextureComparisonError.pixelFormatMismatch(lhs: textureA.pixelFormat, rhs: textureB.pixelFormat)
        }
    }

    private func dispatch(_ pipelineState: MTLComputePipelineState, width: Int, height: Int, encode: (MTLComputeCommandEncoder) -> Void) throws {
        let commandBuffer = try unwrap(commandQueue.makeCommandBuffer(), TextureComparisonError.failedToCreateCommandBuffer)
        let encoder = try unwrap(commandBuffer.makeComputeCommandEncoder(), TextureComparisonError.failedToCreateCommandBuffer)
        encoder.setComputePipelineState(pipelineState)
        encode(encoder)
        let threadgroupWidth = Int(sqrt(Double(pipelineState.maxTotalThreadsPerThreadgroup)))
        encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: MTLSize(width: threadgroupWidth, height: threadgroupWidth, depth: 1))
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        try commandBuffer.error.map { throw $0 }
    }

    /// Per-pixel sum of squared RGBA differences, in units where `peak` is full scale.
    func squaredErrors(_ textureA: MTLTexture, _ textureB: MTLTexture) throws -> (errors: [Double], peak: Double) {
        try validate(textureA, textureB)
        let width = textureA.width
        let height = textureA.height
        let pixelCount = width * height
        let buffer = try unwrap(device.makeBuffer(length: pixelCount * MemoryLayout<Float>.stride, options: .storageModeShared), TextureComparisonError.failedToCreateBuffer)
        let peak = Self.peak(for: textureA.pixelFormat)
        var scale = Float(peak)
        try dispatch(psnrPipelineState, width: width, height: height) { encoder in
            encoder.setTexture(textureA, index: 0)
            encoder.setTexture(textureB, index: 1)
            encoder.setBuffer(buffer, offset: 0, index: 0)
            encoder.setBytes(&scale, length: MemoryLayout<Float>.size, index: 1)
        }
        let pointer = buffer.contents().assumingMemoryBound(to: Float.self)
        let errors = (0..<pixelCount).map { Double(pointer[$0]) }
        return (errors, peak)
    }

    func compare(_ textureA: MTLTexture, _ textureB: MTLTexture, erosionRadius: Int) throws -> CPUCompare.DetailedResult {
        let (errors, peak) = try squaredErrors(textureA, textureB)
        let divisor = Double(errors.count * 4)
        let erodedSum = CPUCompare.erodeErrorMap(errors, width: textureA.width, height: textureA.height, radius: erosionRadius)
        return CPUCompare.DetailedResult(psnr: CPUCompare.psnr(mse: errors.reduce(0, +) / divisor, peak: peak), erodedPSNR: CPUCompare.psnr(mse: erodedSum / divisor, peak: peak))
    }

    func differenceImage(_ textureA: MTLTexture, _ textureB: MTLTexture, erosionRadius: Int?, gain: Double) throws -> CGImage {
        precondition(gain > 0, "gain must be > 0")
        let (errors, peak) = try squaredErrors(textureA, textureB)
        return try CPUCompare.differenceImage(squaredErrors: errors, width: textureA.width, peak: peak, erosionRadius: erosionRadius, gain: gain)
    }

    /// Planar RGB in [-1, 1], sRGB-encoded, for LPIPS.
    func lpipsInput(_ texture: MTLTexture, isLinear: Bool) throws -> [Float] {
        let width = texture.width
        let height = texture.height
        let count = width * height * 3
        let buffer = try unwrap(device.makeBuffer(length: count * MemoryLayout<Float>.stride, options: .storageModeShared), TextureComparisonError.failedToCreateBuffer)
        var encodeSRGB: UInt32 = isLinear ? 1 : 0
        try dispatch(lpipsInputPipelineState, width: width, height: height) { encoder in
            encoder.setTexture(texture, index: 0)
            encoder.setBuffer(buffer, offset: 0, index: 0)
            encoder.setBytes(&encodeSRGB, length: MemoryLayout<UInt32>.size, index: 1)
        }
        return Array(UnsafeBufferPointer(start: buffer.contents().assumingMemoryBound(to: Float.self), count: count))
    }

    func perceptualDistance(_ textureA: MTLTexture, _ textureB: MTLTexture, isLinear: Bool?) throws -> Double {
        try validate(textureA, textureB)
        // _srgb formats decode to linear on read, and float formats are taken as linear.
        let linear = isLinear ?? (Self.isSRGB(textureA.pixelFormat) || Self.isFloat(textureA.pixelFormat))
        let lhs = try lpipsInput(textureA, isLinear: linear)
        let rhs = try lpipsInput(textureB, isLinear: linear)
        return try LPIPS.shared.get().distance(lhs, rhs, width: textureA.width, height: textureA.height)
    }
}
