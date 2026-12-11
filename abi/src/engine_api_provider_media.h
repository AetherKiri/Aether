#pragma once

#include "engine_runtime_provider.h"

namespace aetherkiri::runtime {

// The standalone Flutter host supplies a media table through its create descriptor.
// The cookie distinguishes this private handshake from normal engine callers.
inline constexpr uint64_t kFlutterProviderMediaCookie = 0x414554484D454449ULL;

} // namespace aetherkiri::runtime
