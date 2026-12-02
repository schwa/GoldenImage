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

/// Keeps an error only when no pixel in the (2r+1)x(2r+1) neighborhood is zero. Pixels within
/// `radius` of the border count as having a zero neighbor. Matches CPUCompare.erodeErrorMap.
kernel void erodeErrors(
    device const float *errors [[buffer(0)]],
    device float *eroded [[buffer(1)]],
    constant int &radius [[buffer(2)]],
    constant uint2 &size [[buffer(3)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= size.x || gid.y >= size.y) {
        return;
    }
    uint index = gid.y * size.x + gid.x;
    float value = errors[index];
    int x = int(gid.x);
    int y = int(gid.y);
    if (value == 0 || x < radius || y < radius || x >= int(size.x) - radius || y >= int(size.y) - radius) {
        eroded[index] = 0;
        return;
    }
    for (int dy = -radius; dy <= radius; dy++) {
        for (int dx = -radius; dx <= radius; dx++) {
            if (errors[(y + dy) * int(size.x) + (x + dx)] == 0) {
                eroded[index] = 0;
                return;
            }
        }
    }
    eroded[index] = value;
}

/// Sums each threadgroup's slice of `values` into `partials[group]`. Threadgroup size must be a
/// power of two.
kernel void sumFloats(
    device const float *values [[buffer(0)]],
    device float *partials [[buffer(1)]],
    constant uint &count [[buffer(2)]],
    threadgroup float *scratch [[threadgroup(0)]],
    uint index [[thread_position_in_grid]],
    uint local [[thread_position_in_threadgroup]],
    uint group [[threadgroup_position_in_grid]],
    uint groupSize [[threads_per_threadgroup]]
) {
    scratch[local] = index < count ? values[index] : 0;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint stride = groupSize / 2; stride > 0; stride >>= 1) {
        if (local < stride) {
            scratch[local] += scratch[local + stride];
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (local == 0) {
        partials[group] = scratch[0];
    }
}

/// Grayscale difference: sqrt(error) * scale, clamped to [0, 1], stored as 8-bit (truncated, like
/// CPUCompare.differenceImage). `scale` is gain / (2 * peak).
kernel void grayDifference(
    device const float *errors [[buffer(0)]],
    device uchar *gray [[buffer(1)]],
    constant float &scale [[buffer(2)]],
    constant uint &count [[buffer(3)]],
    uint index [[thread_position_in_grid]]
) {
    if (index >= count) {
        return;
    }
    gray[index] = uchar(min(sqrt(errors[index]) * scale, 1.0) * 255.0);
}

/// Zeroes a nonzero gray pixel that has a zero in its (2r+1)x(2r+1) neighborhood; pixels within
/// `radius` of the border count as having one. Matches CPUCompare.differenceImage erosion.
kernel void erodeGray(
    device const uchar *source [[buffer(0)]],
    device uchar *output [[buffer(1)]],
    constant int &radius [[buffer(2)]],
    constant uint2 &size [[buffer(3)]],
    uint2 gid [[thread_position_in_grid]]
) {
    if (gid.x >= size.x || gid.y >= size.y) {
        return;
    }
    uint index = gid.y * size.x + gid.x;
    uchar value = source[index];
    int x = int(gid.x);
    int y = int(gid.y);
    if (value == 0 || x < radius || y < radius || x >= int(size.x) - radius || y >= int(size.y) - radius) {
        output[index] = 0;
        return;
    }
    for (int dy = -radius; dy <= radius; dy++) {
        for (int dx = -radius; dx <= radius; dx++) {
            if (source[(y + dy) * int(size.x) + (x + dx)] == 0) {
                output[index] = 0;
                return;
            }
        }
    }
    output[index] = value;
}

/// Per-channel |A - B| * gain in sRGB, rounded to 8 bits; alpha is ignored and written opaque.
/// When `encodeSRGB` is set, linear values are sRGB-encoded first. Matches
/// CPUCompare.colorDifferenceImage.
kernel void colorDifference(
    texture2d<float, access::read> textureA [[texture(0)]],
    texture2d<float, access::read> textureB [[texture(1)]],
    device uchar4 *output [[buffer(0)]],
    constant float &gain [[buffer(1)]],
    constant uint &encodeSRGB [[buffer(2)]],
    uint2 gid [[thread_position_in_grid]]
) {
    uint width = textureA.get_width();
    if (gid.x >= width || gid.y >= textureA.get_height()) {
        return;
    }
    float3 a = saturate(textureA.read(gid).rgb);
    float3 b = saturate(textureB.read(gid).rgb);
    if (encodeSRGB != 0) {
        a = select(1.055 * pow(a, 1.0 / 2.4) - 0.055, 12.92 * a, a <= 0.0031308);
        b = select(1.055 * pow(b, 1.0 / 2.4) - 0.055, 12.92 * b, b <= 0.0031308);
    }
    // Quantize each side to 8 bits first, as the CPU path compares 8-bit sRGB pixels.
    float3 difference = abs(round(a * 255.0) - round(b * 255.0)) * gain;
    output[gid.y * width + gid.x] = uchar4(uchar3(round(min(difference, 255.0))), 255);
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
