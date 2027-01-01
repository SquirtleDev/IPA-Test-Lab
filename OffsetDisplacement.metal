#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// Clickteam Offset.fx (JR's chunk 8794 HLSL), exact semantics:
// shift = map(In); off = (width,height) * 2*(shift.rg-0.5) original px;
// out = mean(bg(In+off), bg(In+off +/- (0.5px,0)), bg(In+off +/- (0,0.5px))).
// Map colours are never output. D3D9 default sampler addressing is WRAP,
// so background sampling wraps inside the object rect.
[[stitchable]] half4 offsetDisplacement(
    float2 position,
    SwiftUI::Layer layer,
    float2 rectOrigin,
    float2 rectSize,
    float2 amount,
    float alpha,
    float pixelScale,
    texture2d<half> map
) {
    float2 local = position - rectOrigin;
    if (local.x < 0.0 || local.y < 0.0 ||
        local.x >= rectSize.x || local.y >= rectSize.y || alpha <= 0.0) {
        return layer.sample(position);
    }
    constexpr sampler mapSampler(address::repeat, filter::linear);
    half4 shift = map.sample(mapSampler, local / rectSize);
    float2 off = amount * 2.0 * (float2(shift.r, shift.g) - 0.5);
    float2 center = position + off;
    float tap = 0.5 * pixelScale;
    float2 offsets[5] = {
        float2(0.0, 0.0), float2(tap, 0.0), float2(-tap, 0.0),
        float2(0.0, tap), float2(0.0, -tap)
    };
    half4 displaced = half4(0.0);
    for (int i = 0; i < 5; i++) {
        float2 p = center + offsets[i] - rectOrigin;
        p = rectOrigin + fract(p / rectSize) * rectSize;
        displaced += layer.sample(p);
    }
    displaced /= 5.0;
    return mix(layer.sample(position), displaced, half(clamp(alpha, 0.0, 1.0)));
}
