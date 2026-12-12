#include "rfvp_host.h"
#include <cstring>

int main() {
    if (aether_rfvp_initialize_android(nullptr, nullptr)) return 1;
    void* session = aether_rfvp_new(nullptr);
    if (!session) return 2;
    // Reject a missing Java VM before opening any file or starting CPAL.
    const auto result = aether_rfvp_open(session, "input.hcb", "", "", "", "sjis", "auto", 0);
    const char* error = aether_rfvp_error(session);
    const bool rejected = result != 0 && error && std::strstr(error, "Android audio context");
    aether_rfvp_free(session);
    return rejected ? 0 : 3;
}
