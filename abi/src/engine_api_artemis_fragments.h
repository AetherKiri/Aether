#pragma once

#include <cstdint>

namespace aetherkiri::runtime {

// Internal to the standalone Flutter iOS host. The dispatch handle consumes
// this descriptor extension before the provider sees its create descriptor.
inline constexpr uint64_t kFlutterArtemisFragmentsCookie = 0x4145544846524147ull;

} // namespace aetherkiri::runtime
