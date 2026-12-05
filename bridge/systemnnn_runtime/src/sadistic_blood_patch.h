#pragma once

#include <filesystem>
#include <memory>

namespace aether::systemnnn {

class SadisticBloodPatch {
public:
    // Null when the game has no supported executable patch or already has a loose translation.
    static std::unique_ptr<SadisticBloodPatch> Prepare(const std::filesystem::path &game,
                                                      const std::filesystem::path &cache);
    ~SadisticBloodPatch();
    const std::filesystem::path &root() const { return root_; }

private:
    std::filesystem::path root_;
};

} // namespace aether::systemnnn
