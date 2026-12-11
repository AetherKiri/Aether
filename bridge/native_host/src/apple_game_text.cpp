#include "aether/native_host/apple_game_text.h"
#include "aether/native_host/game_text.h"

#include <CoreGraphics/CoreGraphics.h>

#include <fstream>

namespace aether::native_host {
namespace {

bool ValidFont(std::string_view data) {
    const auto provider = CGDataProviderCreateWithData(nullptr, data.data(), data.size(), nullptr);
    if (!provider) return false;
    const auto font = CGFontCreateWithDataProvider(provider);
    CGDataProviderRelease(provider);
    if (!font) return false;
    const bool valid = CGFontGetNumberOfGlyphs(font) != 0;
    CGFontRelease(font);
    return valid;
}

} // namespace

std::string AppleGameText(const std::string &path, std::string_view action, const std::string &value) {
    return AppleGameTextForRuntime(path, "onscripter", action, value);
}

std::string AppleGameTextForRuntime(const std::string &path, const std::string &runtime,
                                    std::string_view action, const std::string &value) {
    return AppleGameTextInLibrary(path, runtime, action, value, {});
}

std::string AppleGameTextInLibrary(const std::string &path, const std::string &runtime,
                                   std::string_view action, const std::string &value,
                                   const std::string &storage) {
    const auto app_storage = std::filesystem::u8path(storage);
    if (action == "importGameTextTransfer") {
        std::ifstream source(std::filesystem::u8path(value), std::ios::binary);
        char bytes[4097];
        source.read(bytes, sizeof(bytes));
        if (!source.eof() || source.bad()) return R"({"error":"text_transfer_invalid"})";
        return GameTextInLibrary(path, runtime, action, {bytes, static_cast<size_t>(source.gcount())},
                                 app_storage, ValidFont);
    }
    return GameTextInLibrary(path, runtime, action, value, app_storage, ValidFont);
}

} // namespace aether::native_host
