#include <metal_stdlib>
using namespace metal;

// Zeus clean-room post-processing pass: a 21-tap directional shutter blur for
// premultiplied Blossom frames.
struct Fullscreen {
    float4 position [[position]];
    float2 uv;
};

vertex Fullscreen dockFullscreen(uint vertexID [[vertex_id]]) {
    const float2 corner = float2((vertexID << 1u) & 2u, vertexID & 2u);
    return Fullscreen{
        float4(corner.x * 2.0f - 1.0f, 1.0f - corner.y * 2.0f, 0.0f, 1.0f),
        corner
    };
}

fragment half4 dockShutter(
    Fullscreen in [[stage_in]],
    texture2d<half> source [[texture(0)]],
    constant float2& shutter [[buffer(0)]]
) {
    constexpr sampler linearSampler(coord::normalized, address::clamp_to_zero, filter::linear);
    const float4 middle = float4(source.sample(linearSampler, in.uv));
    if (all(shutter == 0.0f)) {
        return half4(middle);
    }

    // One central tap plus ten symmetric pairs with a cosine-tapered kernel.
    float4 accumulated = middle * 1.25f;
    float totalWeight = 1.25f;
    for (int index = 1; index <= 10; ++index) {
        const float t = float(index) / 10.0f;
        const float weight = 0.42f + 0.58f * cos(t * 1.5707963f);
        const float2 offset = shutter * (t * 0.5f);
        const float4 ahead = float4(source.sample(linearSampler, in.uv + offset));
        const float4 behind = float4(source.sample(linearSampler, in.uv - offset));
        accumulated += (ahead + behind) * weight;
        totalWeight += 2.0f * weight;
    }
    return half4(accumulated / totalWeight);
}
