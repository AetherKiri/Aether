#include "aether/native_host/frame_output.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <limits>
#include <new>
#include <string_view>
#include <vector>

namespace {
constexpr size_t pixel_bytes = 4;
constexpr uint32_t sample_one = 256;
constexpr uint32_t maximum_viewport_axis = 4096;
constexpr uint32_t format_mask = AETHER_FRAME_OUTPUT_BGRA | AETHER_FRAME_OUTPUT_OPAQUE;

bool SameSize(aether_frame_output_size first, aether_frame_output_size second) {
    return first.width == second.width && first.height == second.height;
}

bool ValidSize(aether_frame_output_size size) {
    constexpr auto maximum = static_cast<uint32_t>(std::numeric_limits<int32_t>::max());
    return size.width > 0 && size.height > 0 && size.width <= maximum && size.height <= maximum;
}

template <typename View>
bool ValidView(const View &view) {
    if (!view.pixels || !ValidSize(view.size) ||
        view.size.width > std::numeric_limits<size_t>::max() / pixel_bytes) return false;
    const size_t row = view.size.width * pixel_bytes;
    if (view.stride_bytes < row || view.byte_count < row) return false;
    return view.size.height - 1 <= (view.byte_count - row) / view.stride_bytes;
}

bool ValidViews(const aether_frame_output_source *source, const aether_frame_output_target *target) {
    if (!source || !target || !ValidView(*source) || !ValidView(*target)) return false;
    const auto source_address = reinterpret_cast<uintptr_t>(source->pixels);
    const auto target_address = reinterpret_cast<uintptr_t>(target->pixels);
    return target_address >= source_address ? target_address - source_address >= source->byte_count
                                            : source_address - target_address >= target->byte_count;
}

bool ValidSampling(uint32_t sampling) {
    sampling = aether_frame_output_fallback_sampling(sampling);
    return sampling == 0 || sampling == AETHER_FRAME_OUTPUT_NEAREST ||
           sampling == AETHER_FRAME_OUTPUT_BICUBIC || sampling == AETHER_FRAME_OUTPUT_LANCZOS;
}

bool AdvancedSampling(uint32_t sampling) {
    sampling = aether_frame_output_fallback_sampling(sampling);
    return sampling == AETHER_FRAME_OUTPUT_BICUBIC || sampling == AETHER_FRAME_OUTPUT_LANCZOS;
}

aether_frame_output_size FitWithin(aether_frame_output_size source, aether_frame_output_size bounds) {
    const auto scale = std::min(static_cast<double>(bounds.width) / source.width,
                                static_cast<double>(bounds.height) / source.height);
    return {std::max(1u, static_cast<uint32_t>(std::round(source.width * scale))),
            std::max(1u, static_cast<uint32_t>(std::round(source.height * scale)))};
}

struct AxisSample {
    uint32_t first;
    uint32_t second;
    uint32_t weight;
};

AxisSample Sample(uint32_t index, uint32_t source, uint32_t target, bool nearest) {
    const auto center = (index + 0.5) * source / target;
    if (nearest) {
        const auto pixel = std::min(static_cast<uint32_t>(center), source - 1);
        return {pixel, pixel, 0};
    }
    const auto position = std::clamp(center - 0.5, 0.0, static_cast<double>(source - 1));
    const auto first = static_cast<uint32_t>(position);
    return {first, std::min(first + 1, source - 1),
            static_cast<uint32_t>(std::round((position - first) * sample_one))};
}

void WritePixel(uint8_t *destination, const uint8_t *sample, bool bgra, bool opaque) {
    destination[0] = sample[bgra ? 2 : 0];
    destination[1] = sample[1];
    destination[2] = sample[bgra ? 0 : 2];
    destination[3] = opaque ? 255 : sample[3];
}

void CopyFrame(const aether_frame_output_source &source, const aether_frame_output_target &target,
               bool bgra, bool opaque) {
    for (uint32_t y = 0; y < source.size.height; ++y) {
        const auto *input = source.pixels + y * source.stride_bytes;
        auto *output = target.pixels + y * target.stride_bytes;
        if (!bgra && !opaque) {
            std::memcpy(output, input, source.size.width * pixel_bytes);
        } else {
            for (uint32_t x = 0; x < source.size.width; ++x) {
                WritePixel(output + x * pixel_bytes, input + x * pixel_bytes, bgra, opaque);
            }
        }
    }
}

void ScaleNearest(const aether_frame_output_source &source, const aether_frame_output_target &target,
                  const std::vector<AxisSample> &columns, bool bgra, bool opaque) {
    uint32_t previous_row = std::numeric_limits<uint32_t>::max();
    const uint8_t *previous_output = nullptr;
    for (uint32_t y = 0; y < target.size.height; ++y) {
        const auto row = Sample(y, source.size.height, target.size.height, true);
        auto *output = target.pixels + y * target.stride_bytes;
        if (row.first == previous_row) {
            std::memcpy(output, previous_output, target.size.width * pixel_bytes);
            continue;
        }
        previous_row = row.first;
        previous_output = output;
        const auto *input = source.pixels + row.first * source.stride_bytes;
        for (const auto &column : columns) {
            WritePixel(output, input + column.first * pixel_bytes, bgra, opaque);
            output += pixel_bytes;
        }
    }
}

uint16_t MixHorizontal(uint8_t first, uint8_t second, uint32_t weight) {
    return static_cast<uint16_t>(first * (sample_one - weight) + second * weight);
}

struct FilteredRow {
    uint32_t index = std::numeric_limits<uint32_t>::max();
    std::vector<uint16_t> channels;
};

void ScaleLinear(const aether_frame_output_source &source, const aether_frame_output_target &target,
                 const std::vector<AxisSample> &columns, bool bgra, bool opaque) {
    const size_t channels_per_row = target.size.width * pixel_bytes;
    const size_t first_channel = bgra ? 2 : 0;
    const size_t third_channel = bgra ? 0 : 2;
    std::array<FilteredRow, 2> prepared;
    for (auto &row : prepared) row.channels.resize(channels_per_row);
    auto horizontal_row = [&](uint32_t index) {
        // Two adjacent source rows are sufficient. Keep their horizontal sums
        // unrounded so the vertical pass produces a single bilinear result.
        auto &row = prepared[index % prepared.size()];
        if (row.index != index) {
            const auto *input = source.pixels + index * source.stride_bytes;
            auto *output = row.channels.data();
            for (const auto &column : columns) {
                const auto *left = input + column.first * pixel_bytes;
                const auto *right = input + column.second * pixel_bytes;
                output[0] = MixHorizontal(left[first_channel], right[first_channel], column.weight);
                output[1] = MixHorizontal(left[1], right[1], column.weight);
                output[2] = MixHorizontal(left[third_channel], right[third_channel], column.weight);
                output[3] = opaque ? 255 * sample_one : MixHorizontal(left[3], right[3], column.weight);
                output += pixel_bytes;
            }
            row.index = index;
        }
        return row.channels.data();
    };
    for (uint32_t y = 0; y < target.size.height; ++y) {
        const auto row = Sample(y, source.size.height, target.size.height, false);
        const auto *top = horizontal_row(row.first);
        const auto *bottom = horizontal_row(row.second);
        auto *output = target.pixels + y * target.stride_bytes;
        for (size_t channel = 0; channel < channels_per_row; ++channel) {
            const auto rounded = top[channel] * (sample_one - row.weight) + bottom[channel] * row.weight +
                                 sample_one * sample_one / 2;
            output[channel] = static_cast<uint8_t>(rounded / (sample_one * sample_one));
        }
    }
}

struct AdvancedAxisSample {
    std::array<uint32_t, 6> indices;
    std::array<float, 6> weights;
};

struct AdvancedWorkspace {
    aether_frame_output_size source{};
    aether_frame_output_size target{};
    std::vector<AdvancedAxisSample> columns;
    std::vector<AdvancedAxisSample> rows;
    std::vector<float> row_cache;
    uint32_t sampling = 0;
};

float Sinc(float offset) {
    constexpr float pi = 3.14159265359f;
    const float distance = std::abs(offset);
    return distance < 0.0001f ? 1.f : std::sin(pi * distance) / (pi * distance);
}

template <size_t Taps>
AdvancedAxisSample AdvancedSample(uint32_t index, uint32_t source, uint32_t target) {
    constexpr int first_offset = Taps == 4 ? -1 : -2;
    const double position = (index + 0.5) * source / target - 0.5;
    const auto base = static_cast<int64_t>(std::floor(position));
    const auto fraction = static_cast<float>(position - base);
    AdvancedAxisSample sample{};
    for (size_t tap = 0; tap < Taps; ++tap) {
        const int offset = first_offset + static_cast<int>(tap);
        sample.indices[tap] = static_cast<uint32_t>(std::clamp<int64_t>(base + offset, 0, source - 1));
    }
    if constexpr (Taps == 4) {
        // Godot's final Catmull–Rom weights, evaluated at the texel center.
        const auto squared = fraction * fraction;
        const auto cubed = squared * fraction;
        sample.weights = {
            -0.5f * cubed + squared - 0.5f * fraction,
            1.5f * cubed - 2.5f * squared + 1.0f,
            -1.5f * cubed + 2.0f * squared + 0.5f * fraction,
            0.5f * cubed - 0.5f * squared,
        };
    } else {
        float total = 0.f;
        for (size_t tap = 0; tap < Taps; ++tap) {
            const auto offset = first_offset + static_cast<int>(tap) - fraction;
            const auto weight = std::abs(offset) < 3.f ? Sinc(offset) * Sinc(offset / 3.f) : 0.f;
            sample.weights[tap] = weight;
            total += weight;
        }
        // The sum of the 2D kernel factors into the sum on each axis.
        for (auto &weight : sample.weights) weight /= total;
    }
    return sample;
}

template <size_t Taps>
void PrepareAdvanced(AdvancedWorkspace &workspace, aether_frame_output_size source,
                     aether_frame_output_size target, uint32_t sampling) {
    if (workspace.sampling == sampling && SameSize(workspace.source, source) &&
        SameSize(workspace.target, target)) return;
    workspace.sampling = 0;
    workspace.columns.resize(target.width);
    workspace.rows.resize(target.height);
    if (target.width > workspace.row_cache.max_size() / (3 * Taps)) throw std::bad_alloc();
    workspace.row_cache.resize(static_cast<size_t>(target.width) * 3 * Taps);
    for (uint32_t x = 0; x < target.width; ++x) {
        workspace.columns[x] = AdvancedSample<Taps>(x, source.width, target.width);
    }
    for (uint32_t y = 0; y < target.height; ++y) {
        workspace.rows[y] = AdvancedSample<Taps>(y, source.height, target.height);
    }
    workspace.source = source;
    workspace.target = target;
    workspace.sampling = sampling;
}

template <size_t Taps>
void FilterAdvancedRow(const uint8_t *input, float *output, const std::vector<AdvancedAxisSample> &columns) {
    for (const auto &column : columns) {
        float red = 0.f, green = 0.f, blue = 0.f;
        for (size_t tap = 0; tap < Taps; ++tap) {
            const auto *pixel = input + column.indices[tap] * pixel_bytes;
            const auto weight = column.weights[tap];
            red += pixel[0] * weight;
            green += pixel[1] * weight;
            blue += pixel[2] * weight;
        }
        *output++ = red;
        *output++ = green;
        *output++ = blue;
    }
}

uint8_t Quantize(float channel) {
    return static_cast<uint8_t>(std::clamp(channel + 0.5f, 0.f, 255.f));
}

template <size_t Taps>
void ScaleAdvanced(const aether_frame_output_source &source, const aether_frame_output_target &target,
                   AdvancedWorkspace &workspace, uint32_t sampling, bool bgra) {
    PrepareAdvanced<Taps>(workspace, source.size, target.size, sampling);
    const size_t row_channels = static_cast<size_t>(target.size.width) * 3;
    const size_t red = bgra ? 2 : 0;
    const size_t blue = bgra ? 0 : 2;
    std::array<uint32_t, Taps> cached_rows;
    cached_rows.fill(std::numeric_limits<uint32_t>::max());
    for (uint32_t y = 0; y < target.size.height; ++y) {
        const auto &row = workspace.rows[y];
        std::array<const float *, Taps> inputs;
        // The source rows for a destination row are consecutive or clamped
        // edge duplicates. A ring of Taps rows therefore needs no eviction search.
        for (size_t tap = 0; tap < Taps; ++tap) {
            const auto index = row.indices[tap];
            const auto slot = index % Taps;
            auto *filtered = workspace.row_cache.data() + slot * row_channels;
            if (cached_rows[slot] != index) {
                FilterAdvancedRow<Taps>(source.pixels + index * source.stride_bytes, filtered, workspace.columns);
                cached_rows[slot] = index;
            }
            inputs[tap] = filtered;
        }
        auto *output = target.pixels + y * target.stride_bytes;
        for (size_t channel = 0; channel < row_channels; channel += 3, output += pixel_bytes) {
            float color[3]{};
            for (size_t tap = 0; tap < Taps; ++tap) {
                const auto *pixel = inputs[tap] + channel;
                const auto weight = row.weights[tap];
                color[0] += pixel[0] * weight;
                color[1] += pixel[1] * weight;
                color[2] += pixel[2] * weight;
            }
            // Keep signed, unclamped sums between axes to preserve the
            // negative kernel lobes. Godot clamps after the complete sample.
            output[red] = Quantize(color[0]);
            output[1] = Quantize(color[1]);
            output[blue] = Quantize(color[2]);
            output[3] = 255;
        }
    }
}

void Blit(const aether_frame_output_source &source, const aether_frame_output_target &target,
          uint32_t sampling, uint32_t format, AdvancedWorkspace &workspace) {
    const bool bgra = format & AETHER_FRAME_OUTPUT_BGRA;
    const bool opaque = (format & AETHER_FRAME_OUTPUT_OPAQUE) || AdvancedSampling(sampling);
    if (SameSize(source.size, target.size)) {
        CopyFrame(source, target, bgra, opaque);
        return;
    }
    if (sampling == AETHER_FRAME_OUTPUT_BICUBIC) {
        ScaleAdvanced<4>(source, target, workspace, sampling, bgra);
        return;
    }
    if (sampling == AETHER_FRAME_OUTPUT_LANCZOS) {
        ScaleAdvanced<6>(source, target, workspace, sampling, bgra);
        return;
    }
    const bool nearest = sampling == AETHER_FRAME_OUTPUT_NEAREST;
    std::vector<AxisSample> columns(target.size.width);
    for (uint32_t x = 0; x < target.size.width; ++x) {
        columns[x] = Sample(x, source.size.width, target.size.width, nearest);
    }
    if (nearest) ScaleNearest(source, target, columns, bgra, opaque);
    else ScaleLinear(source, target, columns, bgra, opaque);
}
} // namespace

struct aether_frame_output_renderer {
    std::vector<uint8_t> intermediate;
    AdvancedWorkspace advanced;
};

extern "C" aether_frame_output_size aether_frame_output_dimensions(aether_frame_output_size source,
                                                                   const char *mode) {
    if (!ValidSize(source)) return {};
    const std::string_view name = mode ? mode : "";
    aether_frame_output_size bounds{};
    if (name == "1080p") bounds = {1920, 1080};
    else if (name == "2k") bounds = {2560, 1440};
    else if (name == "4k") bounds = {3840, 2160};
    else return source;
    return FitWithin(source, bounds);
}

extern "C" bool aether_frame_output_blit(const aether_frame_output_source *source,
                                         const aether_frame_output_target *target, uint32_t flags) {
    const uint32_t sampling = aether_frame_output_fallback_sampling(flags & ~format_mask);
    if (!ValidSampling(sampling) || !ValidViews(source, target)) return false;
    try {
        AdvancedWorkspace workspace;
        Blit(*source, *target, sampling, flags & format_mask, workspace);
        return true;
    } catch (...) {
        return false;
    }
}

extern "C" aether_frame_output_plan aether_frame_output_make_plan(aether_frame_output_size source,
                                                                  const char *resolution,
                                                                  aether_frame_output_size viewport,
                                                                  uint32_t sampling) {
    if (!ValidSize(source) || !ValidSampling(sampling)) return {};
    const auto intermediate = aether_frame_output_dimensions(source, resolution);
    if (!AdvancedSampling(sampling)) return {intermediate, intermediate, sampling};
    if (!ValidSize(viewport)) return {intermediate, intermediate, 0};
    if (viewport.width > maximum_viewport_axis || viewport.height > maximum_viewport_axis) {
        viewport = FitWithin(viewport, {maximum_viewport_axis, maximum_viewport_axis});
    }
    return {intermediate, viewport, sampling};
}

extern "C" aether_frame_output_renderer *aether_frame_output_renderer_create(void) {
    return new (std::nothrow) aether_frame_output_renderer;
}

extern "C" void aether_frame_output_renderer_destroy(aether_frame_output_renderer *renderer) {
    delete renderer;
}

extern "C" bool aether_frame_output_render(aether_frame_output_renderer *renderer,
                                           const aether_frame_output_source *source,
                                           const aether_frame_output_target *target,
                                           aether_frame_output_plan plan, uint32_t format_flags) {
    plan.sampling = aether_frame_output_fallback_sampling(plan.sampling);
    if ((format_flags & ~format_mask) || !ValidSampling(plan.sampling) || !ValidSize(plan.intermediate) ||
        !ValidViews(source, target) || !SameSize(plan.output, target->size)) return false;
    const bool advanced = AdvancedSampling(plan.sampling);
    if (!advanced && !SameSize(plan.intermediate, plan.output)) return false;
    if (!renderer) {
        if (advanced && !SameSize(source->size, plan.intermediate)) return false;
        return aether_frame_output_blit(source, target, plan.sampling | format_flags);
    }
    try {
        if (!advanced || SameSize(source->size, plan.intermediate)) {
            Blit(*source, *target, plan.sampling, format_flags, renderer->advanced);
            return true;
        }
        if (plan.intermediate.width > renderer->intermediate.max_size() / pixel_bytes) return false;
        const size_t stride = plan.intermediate.width * pixel_bytes;
        if (plan.intermediate.height > renderer->intermediate.max_size() / stride) return false;
        renderer->intermediate.resize(stride * plan.intermediate.height);
        const aether_frame_output_target intermediate_target{
            renderer->intermediate.data(), renderer->intermediate.size(), stride, plan.intermediate};
        Blit(*source, intermediate_target, 0, AETHER_FRAME_OUTPUT_OPAQUE, renderer->advanced);
        const aether_frame_output_source intermediate_source{
            intermediate_target.pixels, intermediate_target.byte_count, stride, plan.intermediate};
        Blit(intermediate_source, *target, plan.sampling, format_flags, renderer->advanced);
        return true;
    } catch (...) {
        return false;
    }
}
