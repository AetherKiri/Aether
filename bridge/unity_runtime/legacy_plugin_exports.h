#pragma once
#include <algorithm>
#include <cstdint>
#include <cstring>
#include <optional>
#include <string_view>

// Inspect the export directory without loading executable code from the game.
namespace aether::unity {
inline bool HasMediaAdapterABI(std::string_view file) {
    auto word = [&](size_t at, unsigned bytes) -> uint32_t {
        if (at > file.size() || bytes > file.size() - at) return 0;
        uint32_t value = 0;
        for (unsigned i = 0; i < bytes; ++i) value |= uint32_t(uint8_t(file[at+i])) << (8*i);
        return value;
    };
    if (file.size() < 64 || file.substr(0,2) != "MZ") return false;
    size_t pe = word(60,4);
    if (pe > file.size() - 24 || file.substr(pe,4) != std::string_view("PE\0\0",4)) return false;
    size_t optional = pe + 24, size = word(pe + 20,2);
    const auto magic = word(optional,2);
    unsigned dirs = magic == 0x10b ? 96 : magic == 0x20b ? 112 : 0;
    if (!dirs || size < dirs + 8 || size > file.size() - optional || !word(optional + dirs - 4,4)) return false;
    size_t sections = optional + size;
    const auto count = word(pe + 6,2);
    if (count > (file.size() - sections)/40) return false;
    auto locate = [&](uint32_t va, size_t bytes) -> std::optional<size_t> {
        if (!va) return {};
        for (unsigned i = 0; i < count; ++i) {
            size_t section = sections + 40*i;
            auto base = word(section+12,4), length = word(section+16,4), raw = word(section+20,4);
            if (va < base || uint64_t(va-base)+bytes > length) continue;
            uint64_t at = uint64_t(raw) + va-base;
            if (at + bytes <= file.size()) return size_t(at);
        }
        return {};
    };
    auto exports = locate(word(optional+dirs,4),40);
    if (!exports) return false;
    auto n = word(*exports+24,4);
    if (n > 65536) return false;
    auto table = locate(word(*exports+32,4),size_t(n)*4);
    if (!table) return false;
    constexpr std::string_view required[] = {"InitAspect","decodewebp","opdec_load","opdec_info","opdec_read","opdec_seek","opdec_free"};
    unsigned found = 0;
    for (unsigned i=0; i<n; ++i) {
        auto start=locate(word(*table+i*4,4),1);
        if (!start) continue;
        for (unsigned j=0; j<sizeof(required)/sizeof(required[0]); ++j) {
            auto key=required[j];
            if (key.size()<file.size()-*start && file[*start+key.size()]=='\0' && file.substr(*start,key.size())==key)
                found |= 1u<<j;
        }
    }
    // Earlier releases of this plug-in only exported the window and WebP entry points.
    // Newer assemblies can still declare the optional Opus imports.
    return (found & 3u) == 3u;
}
}
