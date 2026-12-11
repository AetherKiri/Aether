#pragma once

namespace aether::native_host {

inline constexpr uint32_t kMetalProviderCopyTriangles = 0x40000u;

inline NSString *MetalProviderShader() {
    return @R"MSL(
#include <metal_stdlib>
using namespace metal;

struct FragmentVertex {
    float4 position [[position]];
    float2 coordinate [[user(locn0)]];
};

vertex FragmentVertex fragment_vertex(uint index [[vertex_id]]) {
    float2 position = float2(index == 1 ? 3.0f : -1.0f, index == 2 ? -3.0f : 1.0f);
    return {float4(position, 0, 1), position * float2(0.5f, -0.5f) + 0.5f};
}

struct TriangleParams {
    uint2 origin;
    uint2 extent;
    uint count;
    uint opacity;
    uint mode;
    uint mask_polarity;
};

float edge(float2 a, float2 b, float2 point) {
    return (point.x - a.x) * (b.y - a.y) - (point.y - a.y) * (b.x - a.x);
}

float4 premultiply(float4 color) {
    return float4(color.rgb * color.a, color.a);
}

float4 straight(float4 color) {
    return saturate(float4(color.a > 0.00001f ? color.rgb / color.a : float3(0), color.a));
}

float4 sample_alpha(float4 color, bool already_premultiplied) {
    return already_premultiplied ? color : premultiply(color);
}

float4 bilinear(texture2d<float, access::read> source, float2 coordinates, bool already_premultiplied) {
    uint2 limit = uint2(source.get_width() - 1, source.get_height() - 1);
    float2 center = clamp(coordinates - 0.5f, float2(0), float2(limit));
    uint2 low = uint2(center);
    uint2 high = min(low + 1, limit);
    float2 weight = fract(center);
    return mix(mix(sample_alpha(source.read(low), already_premultiplied),
                   sample_alpha(source.read(uint2(high.x, low.y)), already_premultiplied), weight.x),
               mix(sample_alpha(source.read(uint2(low.x, high.y)), already_premultiplied),
                   sample_alpha(source.read(high), already_premultiplied), weight.x), weight.y);
}

float4 sample_footprint(texture2d<float, access::read> source, float2 position,
                        float2 dx, float2 dy, bool already_premultiplied) {
    const float footprint = max(length(dx), length(dy));
    if (footprint <= 1.0001f) {
        return bilinear(source, position, already_premultiplied);
    }
    // Match the default host bridge footprint when minifying straight RGBA.
    dx *= 0.5f;
    dy *= 0.5f;
    const float4 reduced = (bilinear(source, position - dx - dy, already_premultiplied) +
                            bilinear(source, position + dx - dy, already_premultiplied) +
                            bilinear(source, position - dx + dy, already_premultiplied) +
                            bilinear(source, position + dx + dy, already_premultiplied)) * 0.25f;
    if (already_premultiplied && footprint > (1.0f / 0.9f)) {
        // Keep detail in a minified native model while integrating its alpha edges.
        return (bilinear(source, position, true) + reduced) * 0.5f;
    }
    return reduced;
}

constant uint tvp_alpha_mode = 0x10001u;
constant uint tvp_alpha_d_mode = 0x10002u;
constant uint mask_write_mode = 0x20000u;
constant uint copy_triangles_mode = 0x40000u;
constant uint premultiplied_source = 0x20000000u;

float4 composite(float4 destination, float4 source, uint opacity, uint mode) {
    if (mode == tvp_alpha_mode) {
        // TVP AlphaBlend_HDA_o keeps the destination alpha. These shifts,
        // including rounding negative differences down, are part of the ABI.
        int4 dst = int4(round(destination * 255.0f));
        int4 src = int4(round(source * 255.0f));
        int alpha = (src.a * int(opacity)) >> 8;
        dst.rgb += ((src.rgb - dst.rgb) * alpha) >> 8;
        return float4(dst) / 255.0f;
    }
    if (mode == tvp_alpha_d_mode) {
        // Match Godot's TVP AlphaBlend_d, including its full-opacity fast paths.
        int4 dst = int4(round(destination * 255.0f));
        const int4 src = int4(round(source * 255.0f));
        int alpha = src.a;
        if (opacity == 255u) {
            if (!alpha) return destination;
            if (alpha == 255 || !dst.a) return source;
        } else {
            alpha = (alpha * int(opacity)) >> 8;
        }
        const int denominator = dst.a * (255 - alpha) + 255 * alpha;
        const int blend = !dst.a ? 255 : min(255, (255 * 255 * alpha) / denominator);
        dst.rgb += ((src.rgb - dst.rgb) * blend) >> 8;
        dst.a = 255 - ((255 - dst.a) * (255 - alpha)) / 255;
        return float4(dst) / 255.0f;
    }
    float3 src = source.rgb * source.a;
    float3 dst = destination.rgb * destination.a;
    if (mode == 1u) {
        return straight(float4(dst + src, destination.a));
    }
    if (mode == 2u) {
        return straight(float4(dst * (src + (1.0f - source.a)), destination.a));
    }
    if (mode == 16u) {
        return straight(float4(dst + src * (1.0f - dst), min(destination.a + source.a, 1.0f)));
    }
    return straight(float4(src + dst * (1.0f - source.a),
                           source.a + destination.a * (1.0f - source.a)));
}

float4 interpolated_sample(texture2d<float, access::read> texture,
                           float2 a, float2 b, float2 c, float3 weights,
                           float2 gradient_x, float2 gradient_y, bool already_premultiplied = false) {
    float2 uv = a * weights.x + b * weights.y + c * weights.z;
    float2 du = b - a;
    float2 dv = c - a;
    float2 dx = du * gradient_x.x + dv * gradient_x.y;
    float2 dy = du * gradient_y.x + dv * gradient_y.y;
    if (!all(isfinite(uv)) || !all(isfinite(dx)) || !all(isfinite(dy))) return float4(0);
    return sample_footprint(texture, uv, dx, dy, already_premultiplied);
}

kernel void draw_triangles(device const float4 *vertices [[buffer(0)]],
                           constant TriangleParams &params [[buffer(1)]],
                           device const float2 *mask_coordinates [[buffer(2)]],
                           texture2d<float, access::read> source [[texture(0)]],
                           texture2d<float, access::read> target [[texture(1)]],
                           texture2d<float, access::write> scratch [[texture(2)]],
                           texture2d<float, access::read> mask [[texture(3)]],
                           uint2 local [[thread_position_in_grid]]) {
    if (any(local >= params.extent)) return;
    uint2 target_position = params.origin + local;
    float2 point = float2(target_position) + 0.5f;
    float4 result = target.read(target_position);
    const bool source_pre = (params.mode & premultiplied_source) != 0u;
    const uint mode = params.mode & ~premultiplied_source;
    for (uint triangle = 0; triangle < params.count; ++triangle) {
        float4 a = vertices[triangle * 3];
        float4 b = vertices[triangle * 3 + 1];
        float4 c = vertices[triangle * 3 + 2];
        if (any(point < min(min(a.xy, b.xy), c.xy) - 0.25f) ||
            any(point > max(max(a.xy, b.xy), c.xy) + 0.25f)) continue;
        float area = edge(a.xy, b.xy, c.xy);
        if (!isfinite(area) || abs(area) < 0.00001f) continue;
        float3 weight = float3(edge(b.xy, c.xy, point), edge(c.xy, a.xy, point),
                               edge(a.xy, b.xy, point)) / area;
        if (any(weight < -0.0001f)) continue;

        float2 dx = float2(a.y - c.y, b.y - a.y) / area;
        float2 dy = float2(c.x - a.x, a.x - b.x) / area;
        float coverage = 1.0f;
        if (params.mask_polarity != 0u) {
            uint first = triangle * 3;
            float alpha = interpolated_sample(mask, mask_coordinates[first], mask_coordinates[first + 1],
                                              mask_coordinates[first + 2], weight, dx, dy).a;
            coverage = params.mask_polarity == 1u ? alpha : 1.0f - alpha;
            if (coverage <= 0.00001f) continue;
        }
        float4 color = straight(interpolated_sample(source, a.zw, b.zw, c.zw, weight, dx, dy, source_pre));
        if (mode == copy_triangles_mode) {
            result = color;
            break;
        }
        if (mode != tvp_alpha_mode && mode != tvp_alpha_d_mode) {
            // Inverse Cubism coverage retains the legacy green clear-color key.
            // Positive masks contain authored alpha and can cover green artwork.
            if (params.mask_polarity == 2u && color.g >= 0.70f &&
                color.g > color.r + 0.20f && color.g > color.b + 0.20f) continue;
            color.a *= coverage * (float(params.opacity) / 255.0f);
            if (color.a <= 0.00001f) continue;
        }
        if (mode == mask_write_mode) {
            // Match the Live2D bridge's inverse alpha accumulation across ArtMeshes.
            result = float4(1.0f, 1.0f, 1.0f, result.a * (1.0f - color.a));
        } else {
            result = composite(result, color, params.opacity, mode);
        }
        break; // Adjacent triangles in one surface share a single coverage sample.
    }
    scratch.write(result, local);
}

struct ImageFilterParams {
    uint2 destination_origin;
    uint2 source_origin;
    uint2 coefficients_origin;
    uint2 extent;
    uint taps;
};

float coefficient(texture2d<float, access::read> data, uint2 coordinate) {
    uint4 bytes = uint4(round(data.read(coordinate) * 255.0f));
    return as_type<float>(bytes.x | (bytes.y << 8) | (bytes.z << 16) | (bytes.w << 24));
}

kernel void filter_image(constant ImageFilterParams &params [[buffer(0)]],
                         texture2d<float, access::read> source [[texture(0)]],
                         texture2d<float, access::read> coefficients [[texture(1)]],
                         texture2d<float, access::write> destination [[texture(2)]],
                         uint2 local [[thread_position_in_grid]]) {
    if (any(local >= params.extent)) return;
    uint2 source_position = params.source_origin + local;
    float4 result = 0;
    if (params.taps != 0u) {
        int2 limit = int2(source.get_width() - 1, source.get_height() - 1);
        for (uint tap = 0; tap < params.taps; ++tap) {
            uint2 coordinate = params.coefficients_origin + uint2(tap, 0);
            float dx = coefficient(coefficients, coordinate);
            float dy = coefficient(coefficients, coordinate + uint2(0, 1));
            float weight = coefficient(coefficients, coordinate + uint2(0, 2));
            if (!isfinite(dx) || !isfinite(dy) || !isfinite(weight)) continue;
            int2 offset = int2(round(clamp(float2(dx, dy), -16384.0f, 16384.0f)));
            result += source.read(uint2(clamp(int2(source_position) + offset, int2(0), limit))) * weight;
        }
    } else {
        float4 color = source.read(source_position);
        for (uint row = 0; row < 4; ++row) {
            for (uint column = 0; column < 5; ++column) {
                float value = coefficient(coefficients, params.coefficients_origin + uint2(column, row));
                if (isfinite(value)) result[row] += value * (column == 4 ? 1.0f : color[column]);
            }
        }
    }
    destination.write(saturate(result), params.destination_origin + local);
}
)MSL";
}

} // namespace aether::native_host
