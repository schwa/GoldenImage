import CoreGraphics
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

// swiftlint:disable MTLCreateSystemDefaultDevice
/// Wrapper around `MTLCreateSystemDefaultDevice()` that routes through a project-lint-approved
/// name. See `.swiftlint.yml` for the custom rule enforcing this.
internal func _MTLCreateSystemDefaultDevice() -> MTLDevice? {
    MTLCreateSystemDefaultDevice()
}
// swiftlint:enable MTLCreateSystemDefaultDevice

/// Convert CGImage to Metal texture, normalizing to linear RGB color space.
///
/// Note: We manually extract pixels via CGContext instead of using MTKTextureLoader because
/// MTKTextureLoader unpremultiplies alpha for rendering workflows, but we need premultiplied
/// alpha to match the CPU comparison path and produce correct PSNR values.
internal func makeTexture(from image: CGImage, device: MTLDevice) throws -> MTLTexture {
    guard let linearColorSpace = CGColorSpace(name: CGColorSpace.linearSRGB) else {
        throw TextureComparisonError.failedToCreateTexture
    }

    let width = image.width
    let height = image.height
    let bytesPerPixel = 4
    let bytesPerRow = width * bytesPerPixel
    let totalBytes = width * height * bytesPerPixel

    let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
    var pixels = [UInt8](repeating: 0, count: totalBytes)

    guard let context = CGContext(
        data: &pixels,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: bytesPerRow,
        space: linearColorSpace,
        bitmapInfo: bitmapInfo
    ) else {
        throw TextureComparisonError.failedToCreateTexture
    }

    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .rgba8Unorm,
        width: width,
        height: height,
        mipmapped: false
    )
    descriptor.usage = [.shaderRead]

    guard let texture = device.makeTexture(descriptor: descriptor) else {
        throw TextureComparisonError.failedToCreateTexture
    }

    texture.replace(
        region: MTLRegionMake2D(0, 0, width, height),
        mipmapLevel: 0,
        withBytes: pixels,
        bytesPerRow: bytesPerRow
    )

    return texture
}

extension FileManager {
    func url(ofDirectory directory: URL, named name: String, conformingTo: UTType) -> URL? {
        guard let contents = try? contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentTypeKey]) else {
            return nil
        }

        return contents.first { fileURL in
            let filename = fileURL.deletingPathExtension().lastPathComponent
            guard filename == name else {
                return false
            }

            guard let resourceValues = try? fileURL.resourceValues(forKeys: [.contentTypeKey]),
                let contentType = resourceValues.contentType else {
                return false
            }

            return contentType.conforms(to: conformingTo)
        }
    }
}

extension CGImage {
    func write(to url: URL, type: UTType? = nil, properties: [CFString: Any] = [:]) throws {
        let uti = type ?? UTType(filenameExtension: url.pathExtension) ?? .png
        guard let imageDestination = CGImageDestinationCreateWithURL(url as CFURL, uti.identifier as CFString, 1, nil) else {
            throw NSError(domain: "GoldenImage", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to create image destination at \(url.path)"])
        }
        CGImageDestinationAddImage(imageDestination, self, properties as CFDictionary)
        guard CGImageDestinationFinalize(imageDestination) else {
            throw NSError(domain: "GoldenImage", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to write image to \(url.path)"])
        }
    }
}
