#pragma once

#include <string>

namespace aether::native_host {

struct LaunchRoute;

std::string PrepareLegacyWebKirikiriEntry(const LaunchRoute &route);

} // namespace aether::native_host
