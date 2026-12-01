#include <metal_stdlib>
using namespace metal;

/// Writes the per-pixel sum of squared RGBA differences. Values are scaled by `scale`
/// first (255 for unorm formats, 1 for float formats).
kernel void calculateSquaredDifferences(
    texture2d<float, access::read> textureA [[texture(0)]],
    texture2d<float, access::read> textureB [[texture(1)]],
    device float *squaredDifferences [[buffer(0)]],
    constant float &scale [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= textureA.get_width() || gid.y >= textureA.get_height()) {
        return;
    }
    float4 diff = (textureA.read(gid) - textureB.read(gid)) * scale;
    squaredDifferences[gid.y * textureA.get_width() + gid.x] = dot(diff, diff);
}

/// Writes planar RGB in [-1, 1] for LPIPS. When `encodeSRGB` is set, linear values
/// are sRGB-encoded first. Alpha is ignored; RGB is used as stored.
kernel void makeLPIPSInput(
    texture2d<float, access::read> texture [[texture(0)]],
    device float *output [[buffer(0)]],
    constant uint &encodeSRGB [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint width = texture.get_width();
    uint height = texture.get_height();
    if (gid.x >= width || gid.y >= height) {
        return;
    }
    float3 color = saturate(texture.read(gid).rgb);
    if (encodeSRGB != 0) {
        color = select(1.055 * pow(color, 1.0 / 2.4) - 0.055, 12.92 * color, color <= 0.0031308);
    }
    uint plane = width * height;
    uint index = gid.y * width + gid.x;
    output[index] = color.r * 2.0 - 1.0;
    output[plane + index] = color.g * 2.0 - 1.0;
    output[2 * plane + index] = color.b * 2.0 - 1.0;
}
