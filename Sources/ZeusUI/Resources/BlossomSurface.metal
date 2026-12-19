#include <metal_stdlib>
using namespace metal;

// Clean-room capsule liquid-glass shader written for Zeus.
// Layout matches BlossomUniforms in BlossomMetalRenderer.swift (208 bytes).
struct BlossomUniforms {
    float4 viewport;       // width, height, resting center x/y (points, top-left origin)
    float4 lens;           // lens width, height, platter (0..1), voice (0..1)
    float4 motion;         // speech phase, sector count, ring count, density multiplier
    float4 center;         // displaced center x/y, microphone level, rim strength
    float4 lighting;       // (unused), (unused), neutral pulse, contrast
    float4 highlightX;     // four highlight directions, x components
    float4 highlightY;     // four highlight directions, y components
    float4 neutralWeights; // highlight weights used at rest
    float4 voiceWeights;   // highlight weights while speaking
    float4 highlightShape; // angular width, feather, softness, speech response
    float saturation;
    float breathScale;
    float flight;
    float clearBlend;
    float4 tint;
    float4 accent;         // state-driven accent RGB
};

struct BlossomVertex {
    float4 position [[position]];
    float3 normal;
    float2 materialPoint;
    float radius;
};

// Builds the domed capsule mesh: ring 0 is the hub, ring N is the exact
// capsule rim. xy of each rim entry is the physical outline; zw is the
// pigment outline carried in resting material coordinates.
vertex BlossomVertex blossomVertex(
    uint vertexID [[vertex_id]],
    device const float4* rim [[buffer(0)]],
    constant BlossomUniforms& uniforms [[buffer(1)]]
) {
    const uint sectorCount = max(uint(uniforms.motion.y), 1u);
    const uint ringCount = max(uint(uniforms.motion.z), 1u);
    const uint sector = vertexID == 0u ? 0u : ((vertexID - 1u) / ringCount) % sectorCount;
    const uint ring = vertexID == 0u ? 0u : (1u + (vertexID - 1u) % ringCount);
    const float radial = vertexID == 0u ? 0.0f : float(ring) / float(ringCount);

    const float4 outline = rim[sector];
    const float2 restingCenter = uniforms.viewport.zw;
    const float2 displacedCenter = uniforms.center.xy;
    const float2 outlineOffset = outline.xy - restingCenter;

    // The interior breathes from the hub while the outer rim stays pinned.
    const float interiorScale = mix(uniforms.breathScale, 1.0f, smoothstep(0.78f, 1.0f, radial));
    const float2 point = displacedCenter + outlineOffset * radial * interiorScale;

    const float2 viewport = max(uniforms.viewport.xy, float2(1.0f));
    const float2 normalized = point / viewport;

    BlossomVertex result;
    result.position = float4(
        normalized.x * 2.0f - 1.0f,
        1.0f - normalized.y * 2.0f,
        0.0f,
        1.0f
    );

    const float2 radialDirection = outlineOffset / max(length(outlineOffset), 0.0001f);
    const float dome = sqrt(max(0.0f, 1.0f - 0.86f * radial * radial));
    result.normal = normalize(float3(radialDirection * radial * 0.58f, dome));

    const float2 pigmentOffset = outline.zw - restingCenter;
    result.materialPoint = (2.0f * radial * pigmentOffset) / max(uniforms.lens.xy, float2(1.0f));
    result.radius = radial;
    return result;
}

fragment half4 blossomFragment(
    BlossomVertex in [[stage_in]],
    constant BlossomUniforms& uniforms [[buffer(1)]]
) {
    const float3 normal = normalize(in.normal);
    const float radial = saturate(in.radius);
    const float platter = saturate(uniforms.lens.z);
    const float voice = saturate(uniforms.lens.w);
    const float mic = saturate(uniforms.center.z);
    const float pulse = saturate(uniforms.lighting.z);
    const float3 accent = saturate(uniforms.accent.rgb);

    // Glass body: a cool neutral base tinted toward the active state accent.
    const float3 neutralGlass = float3(0.84f, 0.89f, 0.97f);
    const float accentMix = 0.46f + 0.18f * voice;
    float3 color = mix(neutralGlass, accent, accentMix);

    // Slow pigment current that travels with speech phase and material coordinates.
    const float phase = uniforms.motion.x;
    const float flow = 0.5f + 0.5f * sin(
        in.materialPoint.x * 3.1f + in.materialPoint.y * 2.3f + phase * (1.1f + 2.2f * mic)
    );
    color *= 0.90f + 0.14f * flow * (0.35f + 0.65f * voice);

    // Vertical shading: upper faces catch more light, lower faces deepen slightly.
    const float topFacing = saturate(-normal.y);
    const float bottomFacing = saturate(normal.y);
    color *= 1.0f - 0.12f * bottomFacing + 0.05f * topFacing;

    // Shoulder band and frost lip along the upper rim.
    const float shoulder = smoothstep(0.78f, 0.96f, radial);
    const float topLip = shoulder * pow(topFacing, 1.25f);
    const float bottomLip = shoulder * pow(bottomFacing, 1.6f);
    const float3 frost = mix(float3(1.0f), accent, 0.16f);
    color = mix(color, frost, saturate(topLip * (0.62f + 0.16f * pulse)));
    color += frost * bottomLip * 0.10f * (0.5f + 0.5f * pulse);

    // Fresnel rim and a soft inner glow driven by microphone energy.
    const float fresnel = pow(1.0f - saturate(normal.z), 2.4f);
    color += accent * fresnel * (0.09f + 0.12f * saturate(uniforms.center.w - 0.8f));
    color += accent * (mic * 0.11f * (1.0f - radial));

    // Tiny highlight crests attached to the material coordinates.
    if (radial > 0.35f && (uniforms.lighting.z > 0.0f || voice > 0.0f)) {
        const float2 direction = in.materialPoint / max(length(in.materialPoint), 0.0001f);
        const float4 facing = direction.x * uniforms.highlightX + direction.y * uniforms.highlightY;
        const float4 distanceSquared = max(float4(0.0f), 2.0f - 2.0f * facing);
        const float width = uniforms.highlightShape.x;
        const float feather = uniforms.highlightShape.y;
        const float core = max(0.01f, width - 0.65f * feather);
        const float edge = width + 0.75f * feather;
        const float4 crest = 1.0f - smoothstep(core * core, edge * edge, distanceSquared);
        const float crestBand = smoothstep(0.80f, 0.90f, radial) * (1.0f - smoothstep(0.94f, 0.985f, radial));
        const float neutralEnergy = dot(crest, uniforms.neutralWeights * (uniforms.lighting.z * 0.28f));
        const float voiceEnergy = dot(crest, uniforms.voiceWeights * (voice * 0.40f));
        color = min(float3(1.0f), color + frost * crestBand * (neutralEnergy + voiceEnergy));
    }

    // Saturation and contrast controls from the presentation layer.
    const float3 lumaWeights = float3(0.2126f, 0.7152f, 0.0722f);
    const float luminance = dot(color, lumaWeights);
    color = mix(float3(luminance), color, clamp(uniforms.saturation, 0.0f, 2.0f));
    color = saturate(color + (luminance - 0.5f) * (clamp(uniforms.lighting.w, 0.0f, 4.0f) - 1.0f));

    // Opacity: a translucent glass body with a denser rim and a soft AA edge.
    float opacity = mix(0.64f, 0.68f, platter)
        + 0.020f * shoulder
        + 0.020f * topLip
        + 0.035f * mic * (1.0f - radial);
    opacity = clamp(opacity * clamp(uniforms.motion.w, 0.0f, 1.35f), 0.0f, 0.92f);

    const float aaWidth = max(fwidth(radial), 0.0006f);
    const float coverage = saturate((1.0f - radial) / aaWidth + 0.5f);
    const float diffusion = smoothstep(0.0f, 0.022f, 1.0f - radial);
    const float alpha = opacity * coverage * mix(0.22f, 1.0f, diffusion);

    // Optional flight / debug modes driven by the renderer.
    if (uniforms.flight > 0.5f) {
        if (uniforms.clearBlend > 0.5f) {
            const float light = dot(color, lumaWeights);
            const float highlight = 0.20f + 0.70f * pow(saturate((light - 0.36f) / 0.60f), 3.0f);
            return half4(half3(float3(highlight, 0.0f, highlight * 0.72f) * alpha), half(alpha));
        }
        if (uniforms.tint.w > 0.5f) {
            const float light = saturate(dot(color, lumaWeights));
            const float3 tinted = uniforms.tint.w > 1.5f
                ? mix(uniforms.tint.rgb * 0.18f, uniforms.tint.rgb, light)
                : mix(uniforms.tint.rgb, float3(1.0f), light);
            return half4(half3(tinted * alpha), half(alpha));
        }
    }

    return half4(half3(color * alpha), half(alpha));
}
