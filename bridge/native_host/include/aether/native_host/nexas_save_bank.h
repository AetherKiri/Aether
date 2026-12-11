#pragma once

#include <filesystem>
#include <string_view>
#include <string>

namespace aether::native_host {

struct NexasSaveBank {
    std::filesystem::path root;
    std::string error;
};

// Matches the provider's writable directory without claiming an unowned legacy bank.
NexasSaveBank InspectNexasSaveBank(const std::filesystem::path &game, const std::filesystem::path &user);

// A validated historical game path is an identity only; it is never opened.
NexasSaveBank InspectNexasSaveBankForPath(const std::filesystem::path &canonical_game,
                                          const std::filesystem::path &user);
bool IsNexasSlotLock(std::string_view relative);

} // namespace aether::native_host
