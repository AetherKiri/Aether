#pragma once

namespace aether::native_host {

inline constexpr char kGlesModelVertexShader[] = R"GLSL(#version 300 es
layout(location = 0) in vec2 position;
layout(location = 1) in vec2 source_position;
layout(location = 2) in vec2 mask_position;
uniform vec2 target_size;
out vec2 source_uv;
out vec2 mask_uv;
void main() {
    // Keep row zero in the same order for uploads, target pixels and reads.
    gl_Position = vec4(position * (2.0 / target_size) - 1.0, 0.0, 1.0);
    source_uv = source_position;
    mask_uv = mask_position;
}
)GLSL";

inline constexpr char kGlesModelFragmentShader[] = R"GLSL(#version 300 es
precision highp float;
precision highp int;
in vec2 source_uv;
in vec2 mask_uv;
uniform sampler2D source_texture;
uniform sampler2D target_before_draw;
uniform sampler2D mask_texture;
uniform int blend_flags;
uniform int mask_mode;
uniform bool key_positive_mask;
uniform float opacity;
out vec4 result;

vec4 premultiply(vec4 color) {
    return vec4(color.rgb * color.a, color.a);
}

vec4 straight(vec3 rgb, float alpha) {
    return clamp(vec4(alpha > 0.00001 ? rgb / alpha : vec3(0.0), alpha), 0.0, 1.0);
}

// The Cubism bridge interpolates premultiplied colors to preserve alpha edges.
vec4 bilinear(sampler2D image, vec2 point) {
    ivec2 maximum = textureSize(image, 0) - 1;
    vec2 center = clamp(point - 0.5, vec2(0.0), vec2(maximum));
    ivec2 lo = ivec2(center);
    ivec2 hi = min(lo + 1, maximum);
    vec2 weight = fract(center);
    return mix(mix(premultiply(texelFetch(image, lo, 0)),
                   premultiply(texelFetch(image, ivec2(hi.x, lo.y), 0)), weight.x),
               mix(premultiply(texelFetch(image, ivec2(lo.x, hi.y), 0)),
                   premultiply(texelFetch(image, hi, 0)), weight.x), weight.y);
}

vec4 filtered(sampler2D image, vec2 point) {
    vec2 dx = dFdx(point);
    vec2 dy = dFdy(point);
    if (max(length(dx), length(dy)) <= 1.0001) return bilinear(image, point);
    dx *= 0.5;
    dy *= 0.5;
    return (bilinear(image, point - dx - dy) + bilinear(image, point + dx - dy) +
            bilinear(image, point - dx + dy) + bilinear(image, point + dx + dy)) * 0.25;
}

// Match the Cubism color and alpha modes used by the Godot triangle shader.
vec3 blend_color(int mode, vec3 source, vec3 dest) {
    vec3 sum = source + dest;
    vec3 multiplied = source * dest;
    vec3 screen = 1.0 - (1.0 - source) * (1.0 - dest);
    switch (mode) {
    case 3: return min(sum, 1.0);
    case 4: return sum;
    case 5: return min(source, dest);
    case 6: return multiplied;
    case 7: {
        vec3 burn = 1.0 - min((1.0 - dest) / max(source, 0.000001), 1.0);
        return mix(burn, vec3(1.0), greaterThanEqual(dest, vec3(0.999999)));
    }
    case 8: return max(sum - 1.0, 0.0);
    case 9: return max(source, dest);
    case 10: return sum - multiplied;
    case 11: {
        vec3 dodge = min(dest / max(1.0 - source, 0.000001), 1.0);
        return mix(dodge, vec3(0.0), lessThanEqual(dest, vec3(0.0)));
    }
    case 12: return mix(screen * 2.0 - 1.0, multiplied * 2.0, lessThan(dest, vec3(0.5)));
    case 13: {
        vec3 curve = mix(sqrt(dest), ((16.0 * dest - 12.0) * dest + 4.0) * dest,
                         lessThanEqual(dest, vec3(0.25)));
        return mix(dest + (2.0 * source - 1.0) * (curve - dest),
                   dest - (1.0 - 2.0 * source) * dest * (1.0 - dest),
                   lessThanEqual(source, vec3(0.5)));
    }
    case 14: return mix(screen * 2.0 - 1.0, multiplied * 2.0, lessThan(source, vec3(0.5)));
    case 15: return clamp(2.0 * source + dest - 1.0, 0.0, 1.0);
    default: return source;
    }
}

vec4 composite(vec4 dest, vec4 source) {
    int color_mode = blend_flags & 255;
    int alpha_mode = (blend_flags >> 8) & 255;
    vec3 dest_premul = dest.rgb * dest.a;
    vec3 source_premul = source.rgb * source.a;
    if (alpha_mode == 0) {
        if (color_mode == 1) return straight(dest_premul + source_premul, dest.a);
        if (color_mode == 2) return straight(dest_premul * (source_premul + 1.0 - source.a), dest.a);
        if (color_mode == 16) {
            return straight(dest_premul + source_premul * (1.0 - dest_premul), min(dest.a + source.a, 1.0));
        }
    }
    float overlap = source.a * dest.a;
    float outside_source = dest.a * (1.0 - source.a);
    float outside_dest = source.a * (1.0 - dest.a);
    vec3 weights = vec3(overlap, outside_dest, outside_source);
    switch (alpha_mode) {
    case 1: weights.y = 0.0; break;
    case 2: weights.xy = vec2(0.0); break;
    case 3:
        weights = vec3(min(source.a, dest.a), max(source.a - dest.a, 0.0), max(dest.a - source.a, 0.0));
        break;
    case 4:
        weights = vec3(max(source.a + dest.a - 1.0, 0.0), min(source.a, 1.0 - dest.a),
                       min(dest.a, 1.0 - source.a));
        break;
    }
    vec3 blended = blend_color(color_mode, source.rgb, dest.rgb);
    return straight(blended * weights.x + source.rgb * weights.y + dest.rgb * weights.z,
                    weights.x + weights.y + weights.z);
}

void main() {
    vec4 filtered_source = filtered(source_texture, source_uv);
    vec4 source = straight(filtered_source.rgb, filtered_source.a);
    vec4 dest = texelFetch(target_before_draw, ivec2(gl_FragCoord.xy), 0);
    if (blend_flags == 0x10001) {
        // TVP AlphaBlend_HDA_o shifts signed differences and keeps destination alpha.
        ivec4 src_bytes = ivec4(round(source * 255.0));
        ivec4 dst_bytes = ivec4(round(dest * 255.0));
        int alpha = (src_bytes.a * int(round(opacity * 255.0))) >> 8;
        if (alpha == 0) discard;
        dst_bytes.rgb += ((src_bytes.rgb - dst_bytes.rgb) * alpha) >> 8;
        result = vec4(dst_bytes) / 255.0;
        return;
    }
    if (mask_mode != 0) {
        // Cubism's mask texture stores inverse alpha, initialized to white.
        float inverse = filtered(mask_texture, mask_uv).a;
        source.a *= mask_mode == 1 ? 1.0 - inverse : inverse;
        // Authored positive masks use alpha even over bright green artwork.
        if ((mask_mode == 1 || key_positive_mask) &&
            source.g >= 0.70 && source.g > source.r + 0.20 && source.g > source.b + 0.20) discard;
    }
    source.a *= opacity;
    if (source.a <= 0.00001) discard;
    if (blend_flags == 0x20000) {
        result = vec4(1.0, 1.0, 1.0, dest.a * (1.0 - source.a));
    } else {
        result = composite(dest, source);
    }
}
)GLSL";

inline constexpr char kGlesFilterVertexShader[] = R"GLSL(#version 300 es
out vec2 resultCoord0;
void main() {
    vec2 position = vec2((gl_VertexID << 1) & 2, gl_VertexID & 2);
    resultCoord0 = position;
    gl_Position = vec4(position * 2.0 - 1.0, 0.0, 1.0);
}
)GLSL";

inline constexpr char kGlesImageFilterFragmentShader[] = R"GLSL(#version 300 es
precision highp float;
precision highp int;
uniform highp sampler2D source_texture;
uniform highp sampler2D coefficients_texture;
uniform ivec2 source_offset;
uniform ivec2 coefficients_origin;
uniform int taps;
out vec4 result;

float coefficient(ivec2 point) {
    uvec4 bytes = uvec4(round(texelFetch(coefficients_texture, coefficients_origin + point, 0) * 255.0));
    return uintBitsToFloat(bytes.r | (bytes.g << 8) | (bytes.b << 16) | (bytes.a << 24));
}

void main() {
    ivec2 source_position = ivec2(gl_FragCoord.xy) + source_offset;
    vec4 filtered = vec4(0.0);
    if (taps != 0) {
        ivec2 limit = textureSize(source_texture, 0) - 1;
        for (int tap = 0; tap < taps; ++tap) {
            vec2 offset = vec2(coefficient(ivec2(tap, 0)), coefficient(ivec2(tap, 1)));
            float weight = coefficient(ivec2(tap, 2));
            if (any(isnan(offset)) || any(isinf(offset)) || isnan(weight) || isinf(weight)) continue;
            offset = clamp(offset, vec2(-16384.0), vec2(16384.0));
            ivec2 sample_position = source_position + ivec2(sign(offset) * floor(abs(offset) + 0.5));
            filtered += texelFetch(source_texture, clamp(sample_position, ivec2(0), limit), 0) * weight;
        }
    } else {
        vec4 color = texelFetch(source_texture, source_position, 0);
        for (int row = 0; row < 4; ++row) {
            for (int column = 0; column < 4; ++column) {
                float factor = coefficient(ivec2(column, row));
                if (!isnan(factor) && !isinf(factor)) filtered[row] += factor * color[column];
            }
            float bias = coefficient(ivec2(4, row));
            if (!isnan(bias) && !isinf(bias)) filtered[row] += bias;
        }
    }
    result = clamp(filtered, 0.0, 1.0);
}
)GLSL";

} // namespace aether::native_host
