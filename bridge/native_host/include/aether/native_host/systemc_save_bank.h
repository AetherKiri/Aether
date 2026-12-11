#pragma once

#include <filesystem>
#include <map>
#include <string>
#include <string_view>

namespace aether::native_host {

struct SaveLocationRequest;

struct SystemCExportBank {
    std::filesystem::path root;
    std::map<std::string, std::filesystem::path> files;
    std::string_view error;
};

// Projects the files that first playback would import into the current bank.
SystemCExportBank ResolveSystemCExportBank(const std::filesystem::path &game_root,
                                          const std::filesystem::path &legacy,
                                          const std::filesystem::path &authorized_root,
                                          const std::string &encoding);
SystemCExportBank ResolveNativeSystemCExport(const SaveLocationRequest &request,
                                            const std::string &encoding);

#if defined(__APPLE__) || defined(__ANDROID__)
std::string StandaloneSystemCScriptEncoding(const char *root, std::string_view app_storage);
#endif

} // namespace aether::native_host
