#pragma once

#include <string>
#include <string_view>

namespace aether::native_host {

// The host holds its game and font file grants while this operation runs.
// Returns a JSON reply with an error code or the current portable settings.
std::string AppleGameText(const std::string &path, std::string_view action,
                          const std::string &value = {});

} // namespace aether::native_host
