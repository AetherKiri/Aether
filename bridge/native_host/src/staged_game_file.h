#pragma once

#include <atomic>
#include <filesystem>
#include <fstream>
#include <string_view>

namespace aether::native_host {

class StagedGameFile {
public:
    explicit StagedGameFile(const std::filesystem::path &root) {
        static std::atomic<uint64_t> next{0};
        for (int attempt = 0; attempt < 32; ++attempt) {
            auto candidate = root / (".aether-config-stage-" + std::to_string(next++));
            std::error_code error;
            if (std::filesystem::create_directory(candidate, error)) {
                directory_ = std::move(candidate);
                break;
            }
            if (error && error != std::errc::file_exists) break;
        }
    }

    ~StagedGameFile() {
        if (directory_.empty()) return;
        std::error_code error;
        std::filesystem::remove(file(), error);
        std::filesystem::remove(directory_, error);
    }

    std::filesystem::path file() const { return directory_ / "data"; }

    bool Write(std::string_view data) const {
        if (directory_.empty()) return false;
        std::ofstream output(file(), std::ios::binary);
        output.write(data.data(), static_cast<std::streamsize>(data.size()));
        output.close();
        return static_cast<bool>(output);
    }

private:
    std::filesystem::path directory_;
};

} // namespace aether::native_host
