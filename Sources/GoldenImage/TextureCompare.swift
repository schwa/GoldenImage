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
    let erodePipelineState: MTLComputePipelineState
    let sumPipelineState: MTLComputePipelineState
    let grayDifferencePipelineState: MTLComputePipelineState
    let erodeGrayPipelineState: MTLComputePipelineState
    let colorDifferencePipelineState: MTLComputePipelineState
    let lpipsInputPipelineState: MTLComputePipelineState

    /// Threads per threadgroup for `sumFloats`; must be a power of two.
    static let sumGroupSize = 256

    private init() throws {
        let device = try unwrap(_MTLCreateSystemDefaultDevice(), TextureComparisonError.metalUnavailable)
        self.device = device
        commandQueue = try unwrap(device.makeCommandQueue(), TextureComparisonError.failedToCreateCommandBuffer)
        let library = try device.makeDefaultLibrary(bundle: Bundle.module)
        func makePipeline(_ name: String) throws -> MTLComputePipelineState {
            try device.makeComputePipelineState(function: unwrap(library.makeFunction(name: name), TextureComparisonError.missingShader(name)))
        }
        psnrPipelineState = try makePipeline("calculateSquaredDifferences")
        erodePipelineState = try makePipeline("erodeErrors")
        sumPipelineState = try makePipeline("sumFloats")
        grayDifferencePipelineState = try makePipeline("grayDifference")
        erodeGrayPipelineState = try makePipeline("erodeGray")
        colorDifferencePipelineState = try makePipeline("colorDifference")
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
        try run { encoder in
            encoder.setComputePipelineState(pipelineState)
            encode(encoder)
            Self.dispatch2D(encoder, pipelineState, width: width, height: height)
        }
    }

    /// Encodes all passes into one compute encoder (serial dispatch, so passes see earlier writes) and waits.
    private func run(_ encode: (MTLComputeCommandEncoder) throws -> Void) throws {
        let commandBuffer = try unwrap(commandQueue.makeCommandBuffer(), TextureComparisonError.failedToCreateCommandBuffer)
        let encoder = try unwrap(commandBuffer.makeComputeCommandEncoder(), TextureComparisonError.failedToCreateCommandBuffer)
        try encode(encoder)
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        try commandBuffer.error.map { throw $0 }
    }

    private static func dispatch2D(_ encoder: MTLComputeCommandEncoder, _ pipelineState: MTLComputePipelineState, width: Int, height: Int) {
        let threadgroupWidth = Int(sqrt(Double(pipelineState.maxTotalThreadsPerThreadgroup)))
        encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1), threadsPerThreadgroup: MTLSize(width: threadgroupWidth, height: threadgroupWidth, depth: 1))
    }

    private func encodeSquaredErrors(_ encoder: MTLComputeCommandEncoder, _ textureA: MTLTexture, _ textureB: MTLTexture, into errors: MTLBuffer, peak: Double) {
        var scale = Float(peak)
        encoder.setComputePipelineState(psnrPipelineState)
        encoder.setTexture(textureA, index: 0)
        encoder.setTexture(textureB, index: 1)
        encoder.setBuffer(errors, offset: 0, index: 0)
        encoder.setBytes(&scale, length: MemoryLayout<Float>.size, index: 1)
        Self.dispatch2D(encoder, psnrPipelineState, width: textureA.width, height: textureA.height)
    }

    private func encodeErosion(_ encoder: MTLComputeCommandEncoder, errors: MTLBuffer, into eroded: MTLBuffer, radius: Int, size: MTLSize) {
        let width = size.width
        let height = size.height
        var radius = Int32(radius)
        var size = SIMD2<UInt32>(UInt32(width), UInt32(height))
        encoder.setComputePipelineState(erodePipelineState)
        encoder.setBuffer(errors, offset: 0, index: 0)
        encoder.setBuffer(eroded, offset: 0, index: 1)
        encoder.setBytes(&radius, length: MemoryLayout<Int32>.size, index: 2)
        encoder.setBytes(&size, length: MemoryLayout<SIMD2<UInt32>>.size, index: 3)
        Self.dispatch2D(encoder, erodePipelineState, width: width, height: height)
    }

    /// Writes one partial sum per threadgroup to `partials` starting at `partialOffset` floats.
    private func encodeSum(_ encoder: MTLComputeCommandEncoder, values: MTLBuffer, count: Int, into partials: MTLBuffer, partialOffset: Int) {
        var count32 = UInt32(count)
        encoder.setComputePipelineState(sumPipelineState)
        encoder.setBuffer(values, offset: 0, index: 0)
        encoder.setBuffer(partials, offset: partialOffset * MemoryLayout<Float>.stride, index: 1)
        encoder.setBytes(&count32, length: MemoryLayout<UInt32>.size, index: 2)
        encoder.setThreadgroupMemoryLength(Self.sumGroupSize * MemoryLayout<Float>.stride, index: 0)
        encoder.dispatchThreadgroups(MTLSize(width: Self.groupCount(count), height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: Self.sumGroupSize, height: 1, depth: 1))
    }

    private static func groupCount(_ count: Int) -> Int {
        (count + sumGroupSize - 1) / sumGroupSize
    }

    /// Squared errors, erosion, and both sums run on the GPU; only per-threadgroup partial sums are read back.
    func compare(_ textureA: MTLTexture, _ textureB: MTLTexture, erosionRadius: Int) throws -> CPUCompare.DetailedResult {
        try validate(textureA, textureB)
        let width = textureA.width
        let height = textureA.height
        let count = width * height
        let peak = Self.peak(for: textureA.pixelFormat)
        let errors = try unwrap(device.makeBuffer(length: count * MemoryLayout<Float>.stride, options: .storageModePrivate), TextureComparisonError.failedToCreateBuffer)
        let eroded = try unwrap(device.makeBuffer(length: count * MemoryLayout<Float>.stride, options: .storageModePrivate), TextureComparisonError.failedToCreateBuffer)
        let groups = Self.groupCount(count)
        let partials = try unwrap(device.makeBuffer(length: groups * 2 * MemoryLayout<Float>.stride, options: .storageModeShared), TextureComparisonError.failedToCreateBuffer)
        try run { encoder in
            encodeSquaredErrors(encoder, textureA, textureB, into: errors, peak: peak)
            encodeErosion(encoder, errors: errors, into: eroded, radius: erosionRadius, size: MTLSize(width: width, height: height, depth: 1))
            encodeSum(encoder, values: errors, count: count, into: partials, partialOffset: 0)
            encodeSum(encoder, values: eroded, count: count, into: partials, partialOffset: groups)
        }
        let pointer = partials.contents().assumingMemoryBound(to: Float.self)
        let sum = (0..<groups).reduce(0.0) { $0 + Double(pointer[$1]) }
        let erodedSum = (groups..<(groups * 2)).reduce(0.0) { $0 + Double(pointer[$1]) }
        let divisor = Double(count * 4)
        return CPUCompare.DetailedResult(psnr: CPUCompare.psnr(mse: sum / divisor, peak: peak), erodedPSNR: CPUCompare.psnr(mse: erodedSum / divisor, peak: peak))
    }

    /// Grayscale difference built on the GPU; only the finished 8-bit image is read back.
    func differenceImage(_ textureA: MTLTexture, _ textureB: MTLTexture, erosionRadius: Int?, gain: Double) throws -> CGImage {
        precondition(gain > 0, "gain must be > 0")
        try validate(textureA, textureB)
        let width = textureA.width
        let height = textureA.height
        let count = width * height
        let peak = Self.peak(for: textureA.pixelFormat)
        let errors = try unwrap(device.makeBuffer(length: count * MemoryLayout<Float>.stride, options: .storageModePrivate), TextureComparisonError.failedToCreateBuffer)
        let gray = try unwrap(device.makeBuffer(length: count, options: erosionRadius == nil ? .storageModeShared : .storageModePrivate), TextureComparisonError.failedToCreateBuffer)
        let output = try erosionRadius.map { _ in try unwrap(device.makeBuffer(length: count, options: .storageModeShared), TextureComparisonError.failedToCreateBuffer) } ?? gray
        var scale = Float(gain / (2 * peak))
        var count32 = UInt32(count)
        try run { encoder in
            encodeSquaredErrors(encoder, textureA, textureB, into: errors, peak: peak)
            encoder.setComputePipelineState(grayDifferencePipelineState)
            encoder.setBuffer(errors, offset: 0, index: 0)
            encoder.setBuffer(gray, offset: 0, index: 1)
            encoder.setBytes(&scale, length: MemoryLayout<Float>.size, index: 2)
            encoder.setBytes(&count32, length: MemoryLayout<UInt32>.size, index: 3)
            encoder.dispatchThreads(MTLSize(width: count, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: grayDifferencePipelineState.maxTotalThreadsPerThreadgroup, height: 1, depth: 1))
            if let erosionRadius {
                var radius = Int32(erosionRadius)
                var size = SIMD2<UInt32>(UInt32(width), UInt32(height))
                encoder.setComputePipelineState(erodeGrayPipelineState)
                encoder.setBuffer(gray, offset: 0, index: 0)
                encoder.setBuffer(output, offset: 0, index: 1)
                encoder.setBytes(&radius, length: MemoryLayout<Int32>.size, index: 2)
                encoder.setBytes(&size, length: MemoryLayout<SIMD2<UInt32>>.size, index: 3)
                Self.dispatch2D(encoder, erodeGrayPipelineState, width: width, height: height)
            }
        }
        let pixels = Array(UnsafeBufferPointer(start: output.contents().assumingMemoryBound(to: UInt8.self), count: count))
        return try Pixels.grayImage(pixels, width: width, height: height)
    }

    /// Per-channel `|A - B| * gain` in sRGB, built on the GPU; only the finished image is read back.
    func colorDifferenceImage(_ textureA: MTLTexture, _ textureB: MTLTexture, gain: Double, isLinear: Bool?) throws -> CGImage {
        precondition(gain > 0, "gain must be > 0")
        try validate(textureA, textureB)
        let width = textureA.width
        let height = textureA.height
        let output = try unwrap(device.makeBuffer(length: width * height * 4, options: .storageModeShared), TextureComparisonError.failedToCreateBuffer)
        var gain = Float(gain)
        var encodeSRGB: UInt32 = (isLinear ?? Self.isLinear(textureA.pixelFormat)) ? 1 : 0
        try dispatch(colorDifferencePipelineState, width: width, height: height) { encoder in
            encoder.setTexture(textureA, index: 0)
            encoder.setTexture(textureB, index: 1)
            encoder.setBuffer(output, offset: 0, index: 0)
            encoder.setBytes(&gain, length: MemoryLayout<Float>.size, index: 1)
            encoder.setBytes(&encodeSRGB, length: MemoryLayout<UInt32>.size, index: 2)
        }
        let pixels = Array(UnsafeBufferPointer(start: output.contents().assumingMemoryBound(to: UInt8.self), count: width * height * 4))
        return try Pixels.rgbImage(pixels, width: width, height: height)
    }

    /// `_srgb` formats decode to linear on read, and float formats are taken as linear.
    static func isLinear(_ pixelFormat: MTLPixelFormat) -> Bool {
        isSRGB(pixelFormat) || isFloat(pixelFormat)
    }

    /// The LPIPS input for both textures in one GPU buffer: `[2, 3, height, width]` planar RGB in
    /// [-1, 1], sRGB-encoded. It stays on the GPU and feeds MPSGraph directly.
    func lpipsInput(_ textureA: MTLTexture, _ textureB: MTLTexture, isLinear: Bool) throws -> MTLBuffer {
        let width = textureA.width
        let height = textureA.height
        let imageLength = width * height * 3 * MemoryLayout<Float>.stride
        let buffer = try unwrap(device.makeBuffer(length: imageLength * 2, options: .storageModePrivate), TextureComparisonError.failedToCreateBuffer)
        var encodeSRGB: UInt32 = isLinear ? 1 : 0
        try run { encoder in
            encoder.setComputePipelineState(lpipsInputPipelineState)
            encoder.setBytes(&encodeSRGB, length: MemoryLayout<UInt32>.size, index: 1)
            for (index, texture) in [textureA, textureB].enumerated() {
                encoder.setTexture(texture, index: 0)
                encoder.setBuffer(buffer, offset: index * imageLength, index: 0)
                Self.dispatch2D(encoder, lpipsInputPipelineState, width: width, height: height)
            }
        }
        return buffer
    }

    func perceptualDistance(_ textureA: MTLTexture, _ textureB: MTLTexture, isLinear: Bool?) throws -> Double {
        try validate(textureA, textureB)
        try LPIPS.checkSize(width: textureA.width, height: textureA.height)
        let input = try lpipsInput(textureA, textureB, isLinear: isLinear ?? Self.isLinear(textureA.pixelFormat))
        return try LPIPS.shared.get().distance(input: input, width: textureA.width, height: textureA.height)
    }

    /// Images are drawn as premultiplied 8-bit sRGB (composited over black), then follow the texture path.
    func perceptualDistance(_ lhs: CGImage, _ rhs: CGImage) throws -> Double {
        guard lhs.width == rhs.width, lhs.height == rhs.height else {
            throw TextureComparisonError.dimensionMismatch
        }
        try LPIPS.checkSize(width: lhs.width, height: lhs.height)
        return try perceptualDistance(sRGBTexture(lhs), sRGBTexture(rhs), isLinear: false)
    }

    /// `rgba8Unorm` holding premultiplied 8-bit sRGB-encoded values (composited over black).
    func sRGBTexture(_ image: CGImage) throws -> MTLTexture {
        let pixels = try Pixels.rgba8(image, colorSpace: ColorSpaces.sRGB)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: image.width, height: image.height, mipmapped: false)
        descriptor.usage = [.shaderRead]
        let texture = try unwrap(device.makeTexture(descriptor: descriptor))
        texture.replace(region: MTLRegionMake2D(0, 0, image.width, image.height), mipmapLevel: 0, withBytes: pixels, bytesPerRow: image.width * 4)
        return texture
    }
}
