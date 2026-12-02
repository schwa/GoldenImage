#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

/// Multiplies RGB by `gain` and clamps. Used to apply difference gain at display time.
[[ stitchable ]] half4 applyGain(float2 position, half4 color, float gain) {
    return half4(min(color.rgb * half(gain), color.a), color.a);
}
