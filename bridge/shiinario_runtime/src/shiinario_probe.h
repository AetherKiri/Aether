#pragma once

#include "utf8_path.h"

#include <algorithm>
#include <array>
#include <cctype>
#include <cstdint>
#include <filesystem>
#include <fstream>
#include <string>
#include <string_view>

namespace aether::shiinario {

inline std::string AsciiLower(std::string_view text) {
    std::string out;
    out.reserve(text.size());
    for (unsigned char ch : text) {
        out.push_back(static_cast<char>(ch >= 'A' && ch <= 'Z' ? ch + ('a' - 'A') : ch));
    }
    return out;
}

inline std::string_view TrimIniLine(std::string_view line) {
    while (!line.empty()) {
        unsigned char ch = static_cast<unsigned char>(line.front());
        if (ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n' || ch == '\v' || ch == '\f') {
            line.remove_prefix(1);
        } else {
            break;
        }
    }
    while (!line.empty()) {
        unsigned char ch = static_cast<unsigned char>(line.back());
        if (ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n' || ch == '\v' || ch == '\f') {
            line.remove_suffix(1);
        } else {
            break;
        }
    }
    return line;
}

inline bool IsWarcArchiveFile(const std::filesystem::path &path) {
    std::ifstream file(path, std::ios::binary);
    if (!file) return false;
    std::array<char, 8> header{};
    file.read(header.data(), static_cast<std::streamsize>(header.size()));
    if (file.gcount() != static_cast<std::streamsize>(header.size())) return false;
    const std::string_view magic(header.data(), 7);
    const char minor = header[7];
    return magic == "WARC 1." && minor >= '0' && minor <= '7';
}

inline bool IsShiinaRioEngineIniHeader(std::string_view content) {
    // Strip optional UTF-8 BOM.
    if (content.size() >= 3 &&
        static_cast<unsigned char>(content[0]) == 0xEF &&
        static_cast<unsigned char>(content[1]) == 0xBB &&
        static_cast<unsigned char>(content[2]) == 0xBF) {
        content.remove_prefix(3);
    }

    // "[椎名里緒" in Shift-JIS (CP932) and UTF-8, plus "[rio shiina" (ASCII case-insensitive).
    constexpr std::string_view kSjisHeader("\x5b\x92\xc5\x96\xbc\x97\xa2\x8f\x8f", 9);
    constexpr std::string_view kUtf8Header("\x5b\xe6\xa4\x8e\xe5\x90\x8d\xe9\x87\x8c\xe7\xb7\x92", 13);
    constexpr std::string_view kAsciiHeader("[rio shiina", 11);

    while (!content.empty()) {
        const auto end = content.find('\n');
        const auto line = TrimIniLine(content.substr(0, end));
        if (!line.empty() && line.front() != ';') {
            if (line.size() >= kSjisHeader.size() &&
                line.substr(0, kSjisHeader.size()) == kSjisHeader) {
                return true;
            }
            if (line.size() >= kUtf8Header.size() &&
                line.substr(0, kUtf8Header.size()) == kUtf8Header) {
                return true;
            }
            if (line.size() >= kAsciiHeader.size() &&
                AsciiLower(line.substr(0, kAsciiHeader.size())) == kAsciiHeader) {
                return true;
            }
            return false;
        }
        if (end == std::string_view::npos) break;
        content.remove_prefix(end + 1);
    }
    return false;
}

inline bool IsShiinaRioIniFile(const std::filesystem::path &path) {
    constexpr std::uintmax_t kMaxIniBytes = 1024 * 1024;
    std::error_code ec;
    const auto size = std::filesystem::file_size(path, ec);
    if (ec || size == 0 || size > kMaxIniBytes) return false;
    std::ifstream file(path, std::ios::binary);
    if (!file) return false;
    std::string buffer(static_cast<size_t>(std::min<std::uintmax_t>(size, 64 * 1024)), '\0');
    file.read(buffer.data(), static_cast<std::streamsize>(buffer.size()));
    buffer.resize(static_cast<size_t>(file.gcount()));
    return IsShiinaRioEngineIniHeader(buffer);
}

inline int32_t ProbeShiinaRioDirectory(const char *raw_path) {
    try {
        if (!raw_path || !*raw_path) return 0;
        namespace fs = std::filesystem;
        std::error_code ec;
        fs::path root = PathFromUtf8(raw_path);
        if (fs::is_regular_file(root, ec)) {
            root = root.parent_path();
        }
        ec.clear();
        if (root.empty() || !fs::is_directory(root, ec)) return 0;

        bool has_warc = false;
        bool has_engine_ini = false;
        for (const auto &entry : fs::directory_iterator(root, fs::directory_options::skip_permission_denied, ec)) {
            std::error_code entry_ec;
            if (!entry.is_regular_file(entry_ec)) continue;
            const auto ext = AsciiLower(PathToUtf8(entry.path().extension()));
            if (!has_warc && ext == ".war") {
                has_warc = IsWarcArchiveFile(entry.path());
            } else if (!has_engine_ini && ext == ".ini") {
                has_engine_ini = IsShiinaRioIniFile(entry.path());
            }
            if (has_warc && has_engine_ini) return 95;
        }
        return 0;
    } catch (...) {
        return 0;
    }
}

} // namespace aether::shiinario
