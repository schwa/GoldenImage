import CoreGraphics
import Foundation

// For system calls that return nil only when resources run out.
internal func unwrap<T>(_ value: T?, _ error: Error = TextureComparisonError.failedToCreateTexture) throws -> T {
    guard let value else {
        throw error
    }
    return value
}

internal enum ColorSpaces {
    static let sRGB = named(CGColorSpace.sRGB)
    static let linearSRGB = named(CGColorSpace.linearSRGB)
    static let extendedLinearSRGB = named(CGColorSpace.extendedLinearSRGB)
    static let linearGray = named(CGColorSpace.linearGray)

    private static func named(_ name: CFString) -> CGColorSpace {
        guard let colorSpace = CGColorSpace(name: name) else {
            fatalError("System color space \(name) is unavailable")
        }
        return colorSpace
    }
}

internal enum Pixels {
    /// Premultiplied RGBA8.
    static func rgba8(_ image: CGImage, colorSpace: CGColorSpace) throws -> [UInt8] {
        try draw(image, colorSpace: colorSpace, bitsPerComponent: 8, bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// Premultiplied RGBA float32 in extended linear sRGB.
    static func rgbaFloat(_ image: CGImage) throws -> [Float] {
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGBitmapInfo.floatComponents.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        return try draw(image, colorSpace: ColorSpaces.extendedLinearSRGB, bitsPerComponent: 32, bitmapInfo: bitmapInfo)
    }

    static func grayImage(_ pixels: [UInt8], width: Int, height: Int) throws -> CGImage {
        var pixels = pixels
        return try pixels.withUnsafeMutableBytes { buffer in
            let context = try unwrap(CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: ColorSpaces.linearGray, bitmapInfo: CGImageAlphaInfo.none.rawValue))
            return try unwrap(context.makeImage())
        }
    }

    /// Opaque sRGB image from RGBA8 pixels; alpha bytes are ignored.
    static func rgbImage(_ pixels: [UInt8], width: Int, height: Int) throws -> CGImage {
        var pixels = pixels
        return try pixels.withUnsafeMutableBytes { buffer in
            let context = try unwrap(CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: ColorSpaces.sRGB, bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue))
            return try unwrap(context.makeImage())
        }
    }

    private static func draw<Component: Numeric>(_ image: CGImage, colorSpace: CGColorSpace, bitsPerComponent: Int, bitmapInfo: UInt32) throws -> [Component] {
        let width = image.width
        let height = image.height
        var pixels = [Component](repeating: 0, count: width * height * 4)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try unwrap(CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: bitsPerComponent, bytesPerRow: width * 4 * MemoryLayout<Component>.stride, space: colorSpace, bitmapInfo: bitmapInfo))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return pixels
    }
}
