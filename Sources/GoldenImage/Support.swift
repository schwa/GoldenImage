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
    let pixels = try Pixels.rgba8(image, colorSpace: ColorSpaces.linearSRGB)
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: image.width, height: image.height, mipmapped: false)
    descriptor.usage = [.shaderRead]
    let texture = try unwrap(device.makeTexture(descriptor: descriptor))
    texture.replace(region: MTLRegionMake2D(0, 0, image.width, image.height), mipmapLevel: 0, withBytes: pixels, bytesPerRow: image.width * 4)
    return texture
}

extension FileManager {
    func url(ofDirectory directory: URL, named name: String, conformingTo: UTType) -> URL? {
        guard let contents = try? contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentTypeKey]) else {
            return nil
        }

        return contents.first { fileURL in
            let contentType = (try? fileURL.resourceValues(forKeys: [.contentTypeKey]))?.contentType
            return fileURL.deletingPathExtension().lastPathComponent == name && contentType?.conforms(to: conformingTo) == true
        }
    }
}

extension CGImage {
    func write(to url: URL, type: UTType? = nil, properties: [CFString: Any] = [:]) throws {
        let uti = type ?? UTType(filenameExtension: url.pathExtension) ?? .png
        let destination = CGImageDestinationCreateWithURL(url as CFURL, uti.identifier as CFString, 1, nil)
        if let destination {
            CGImageDestinationAddImage(destination, self, properties as CFDictionary)
        }
        guard let destination, CGImageDestinationFinalize(destination) else {
            throw NSError(domain: "GoldenImage", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to write image to \(url.path)"])
        }
    }
}
