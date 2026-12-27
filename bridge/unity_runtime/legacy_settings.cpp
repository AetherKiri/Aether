#include "legacy_settings.h"
#include <algorithm>
#include <array>
#include <cstdint>
#include <fstream>
#include <stdexcept>
#include <string>
#include <vector>

namespace aether::unity {
namespace {
[[noreturn]] void Invalid() { throw std::runtime_error("Invalid Unity 2017/2018 BuildSettings."); }

class Reader {
    const uint8_t *data;
    size_t length, pos = 0;
public:
    Reader(const uint8_t *data, size_t length) : data(data), length(length) {}
    size_t position() const { return pos; }
    size_t remaining() const { return length - pos; }
    void skip(size_t n) { if (n > remaining()) Invalid(); pos += n; }
    void align() { skip((4 - (pos & 3)) & 3); }
    uint32_t number() {
        skip(4);
        const auto *p = data + pos - 4;
        return uint32_t(p[0]) | uint32_t(p[1]) << 8 | uint32_t(p[2]) << 16 | uint32_t(p[3]) << 24;
    }
    std::string_view cstring() {
        const auto *start = data + pos, *end = std::find(start, data + length, uint8_t{0});
        if (end == data + length) Invalid();
        skip(end - start + 1);
        return {reinterpret_cast<const char *>(start), size_t(end - start)};
    }
    std::string_view string() {
        const auto n = number();
        const auto *start = data + pos;
        skip(n); align();
        return {reinterpret_cast<const char *>(start), n};
    }
    void array(size_t stride) {
        const auto n = number();
        if (n > remaining() / stride) Invalid();
        skip(n * stride);
    }
};

uint32_t HeaderWord(const uint8_t *p) {
    return uint32_t(p[0]) << 24 | uint32_t(p[1]) << 16 | uint32_t(p[2]) << 8 | uint32_t(p[3]);
}

// Both pinned players serialize four string arrays, a GUID and fourteen bools,
// then the engine version, a build string, two hash tables and the renderer list.
size_t RendererOffset(Reader settings, std::string_view version) {
    for (unsigned i = 0; i < 4; ++i) {
        const auto count = settings.number();
        if (count > settings.remaining() / 4) Invalid();
        for (uint32_t j = 0; j < count; ++j) settings.string();
    }
    settings.skip(16 + 14); settings.align();
    if (settings.string() != version) Invalid();
    settings.string();
    settings.array(20); settings.array(32);
    const auto count = settings.number();
    if (count == 0 || count != settings.remaining() / 4 || settings.remaining() % 4) Invalid();
    return settings.position();
}
}

void SelectLegacyRenderer(const std::filesystem::path &path, std::string_view version, LegacyRenderer renderer) {
    if (version != "2017.4.8f1" && version != "2018.2.19f1")
        throw std::runtime_error("No format-17 BuildSettings layout for this player.");
    std::fstream file(path, std::ios::in | std::ios::out | std::ios::binary);
    std::array<uint8_t,20> header{};
    if (!file.read(reinterpret_cast<char *>(header.data()), header.size())) Invalid();
    const auto metadata = HeaderWord(header.data()), total = HeaderWord(header.data()+4);
    const auto start = HeaderWord(header.data()+12);
    if (HeaderWord(header.data()+8) != 17 || header[16] != 0 || metadata > 64u*1024*1024 ||
        start < uint64_t(metadata) + header.size() || start > total || total != std::filesystem::file_size(path)) Invalid();
    std::vector<uint8_t> table(metadata);
    if (!file.read(reinterpret_cast<char *>(table.data()), table.size())) Invalid();
    Reader types(table.data(), table.size());
    // 2017.3.1 has the same format-17 BuildSettings layout as 2017.4.8.
    // Check the original revision against the object before the importer
    // upgrades the staged data for the selected player.
    const auto source = types.cstring();
    if (source != version && !(version == "2017.4.8f1" && source == "2017.3.1f1")) Invalid();
    types.skip(4); // build target
    if (!types.remaining()) Invalid();
    const bool tree = table[types.position()] != 0;
    types.skip(1);
    const auto count = types.number();
    if (count > types.remaining() / 23) Invalid();
    std::vector<uint32_t> classes;
    for (uint32_t i = 0; i < count; ++i) {
        const auto id = types.number();
        classes.push_back(id);
        types.skip(3 + 16 + (id == 114 ? 16 : 0));
        if (tree) {
            const auto nodes = types.number(), strings = types.number();
            if (nodes > types.remaining() / 24) Invalid();
            types.skip(nodes * 24); types.skip(strings);
        }
    }
    const auto objects = types.number();
    if (objects > types.remaining() / 20) Invalid();
    uint64_t offset = 0;
    uint32_t size = 0;
    for (uint32_t i = 0; i < objects; ++i) {
        types.align(); types.skip(8); // path ID
        const uint64_t location = uint64_t(start) + types.number();
        const auto length = types.number(), type = types.number();
        if (type >= classes.size() || location + length > total) Invalid();
        if (classes[type] == 141) {
            if (size || !length) Invalid();
            offset = location; size = length;
        }
    }
    if (!size || size > 64u*1024*1024) Invalid();
    std::vector<uint8_t> settings(size);
    file.seekg(offset);
    if (!file.read(reinterpret_cast<char *>(settings.data()), settings.size())) Invalid();
    const auto position = RendererOffset(Reader(settings.data(), settings.size()), source);
    const char value[4] = {static_cast<char>(renderer), 0, 0, 0};
    file.seekp(offset + position);
    if (!file.write(value, sizeof(value)).flush()) throw std::runtime_error("Could not set the Unity renderer.");
}
}
