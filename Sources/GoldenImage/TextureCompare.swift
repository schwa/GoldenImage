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
    /// Textures have different pixel formats and cannot be compared.
    case pixelFormatMismatch(lhs: MTLPixelFormat, rhs: MTLPixelFormat)
}

internal final class TextureCompare: Sendable {
    static let shared = TextureCompare()

    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    let psnrPipelineState: MTLComputePipelineState
    let lpipsInputPipelineState: MTLComputePipelineState

    private init() {
        guard let device = _MTLCreateSystemDefaultDevice() else {
            fatalError("Metal is not supported on this device")
        }
        self.device = device

        guard let commandQueue = device.makeCommandQueue() else {
            fatalError("Failed to create Metal command queue")
        }
        self.commandQueue = commandQueue

        let library: MTLLibrary
        if let bundleLibrary = try? device.makeDefaultLibrary(bundle: Bundle.module) {
            library = bundleLibrary
        } else if let defaultLibrary = device.makeDefaultLibrary() {
            library = defaultLibrary
        } else {
            fatalError("Failed to load Metal shader library")
        }

        func makePipeline(_ name: String) -> MTLComputePipelineState {
            guard let function = library.makeFunction(name: name) else {
                fatalError("Failed to find Metal function '\(name)'")
            }
            guard let pipelineState = try? device.makeComputePipelineState(function: function) else {
                fatalError("Failed to create Metal compute pipeline state for '\(name)'")
            }
            return pipelineState
        }
        psnrPipelineState = makePipeline("calculateSquaredDifferences")
        lpipsInputPipelineState = makePipeline("makeLPIPSInput")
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
        guard let commandBuffer = commandQueue.makeCommandBuffer(), let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw TextureComparisonError.failedToCreateCommandBuffer
        }
        encoder.setComputePipelineState(pipelineState)
        encode(encoder)
        let threadgroupWidth = Int(sqrt(Double(pipelineState.maxTotalThreadsPerThreadgroup)))
        encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: MTLSize(width: threadgroupWidth, height: threadgroupWidth, depth: 1))
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        if let error = commandBuffer.error {
            throw error
        }
    }

    /// Per-pixel sum of squared RGBA differences, in units where `peak` is full scale.
    func squaredErrors(_ textureA: MTLTexture, _ textureB: MTLTexture) throws -> (errors: [Double], peak: Double) {
        try validate(textureA, textureB)
        let width = textureA.width
        let height = textureA.height
        let pixelCount = width * height
        guard let buffer = device.makeBuffer(length: pixelCount * MemoryLayout<Float>.stride, options: .storageModeShared) else {
            throw TextureComparisonError.failedToCreateBuffer
        }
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
        func psnr(_ mse: Double) -> Double {
            // 120 dB cap matches ImageMagick.
            mse == 0 ? 120.0 : min(20.0 * log10(peak / sqrt(mse)), 120.0)
        }
        return CPUCompare.DetailedResult(psnr: psnr(errors.reduce(0, +) / divisor), erodedPSNR: psnr(erodedSum / divisor))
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
        guard let buffer = device.makeBuffer(length: count * MemoryLayout<Float>.stride, options: .storageModeShared) else {
            throw TextureComparisonError.failedToCreateBuffer
        }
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
