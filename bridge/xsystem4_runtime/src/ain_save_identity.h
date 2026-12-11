#pragma once

#include <algorithm>
#include <charconv>
#include <cstddef>
#include <cstdint>
#include <filesystem>
#include <iterator>
#include <string>
#include <string_view>

namespace aetherkiri::xsystem4 {

struct AinSaveIdentity {
    std::string canonical;
    std::string previous;
};

inline std::filesystem::path SelectLocalAinSaveBank(const std::filesystem::path &bank_root,
                                                    const AinSaveIdentity &identity) {
    namespace fs = std::filesystem;
    const auto canonical = bank_root / identity.canonical;
    if (identity.previous.empty()) return canonical;
    std::error_code error;
    if (!fs::is_directory(fs::symlink_status(bank_root, error))) return canonical;
    const auto status = fs::symlink_status(canonical, error);
    if (error && error != std::errc::no_such_file_or_directory) return canonical;
    if (fs::exists(status) && (!fs::is_directory(status) || !fs::is_empty(canonical, error) || error))
        return canonical;
    const auto previous = bank_root / identity.previous;
    if (fs::is_directory(fs::symlink_status(previous, error)) &&
        !fs::is_empty(previous, error) && !error) return previous;
    return canonical;
}

inline std::string KeepBothAinBase(std::string_view name) {
    constexpr std::string_view ending = ").ain";
    if (name.size() <= ending.size() ||
        name.substr(name.size() - ending.size()) != ending) return {};
    const auto suffix = name.rfind(" (");
    const auto close = name.size() - ending.size();
    if (suffix == name.npos || suffix == 0 || suffix + 2 >= close) return {};

    const auto number = name.substr(suffix + 2, close - suffix - 2);
    if (number.front() == '0' || number.size() > 5) return {};
    unsigned index = 0;
    const auto parsed = std::from_chars(number.data(), number.data() + number.size(), index);
    // These are the numbers published by shared archive Keep both.
    if (parsed.ec != std::errc{} || parsed.ptr != number.data() + number.size() ||
        index < 2 || index > 10000) return {};
    return std::string(name.substr(0, suffix)) + ".ain";
}

template <typename Scripts, typename Equal>
bool IsIdenticalAinAlias(const Scripts &scripts, const typename Scripts::value_type &alias,
                         Equal equal) {
    const auto base = KeepBothAinBase(alias.first);
    if (base.empty()) return false;
    const auto candidate = std::lower_bound(scripts.begin(), scripts.end(), base,
        [](const auto &entry, const auto &name) { return entry.first < name; });
    if (candidate == scripts.end() || candidate->first != base) return false;
    const auto next = std::next(candidate);
    return (next == scripts.end() || next->first != base) && equal(candidate->second, alias.second);
}

template <typename ReadLeft, typename ReadRight>
bool EqualAinBytes(uint64_t size, ReadLeft read_left, ReadRight read_right) {
    constexpr uint64_t chunk_size = 65536;
    for (uint64_t offset = 0; offset < size;) {
        const auto count = static_cast<size_t>(std::min(chunk_size, size - offset));
        const auto left = read_left(offset, count);
        if (left.size() != count || left != read_right(offset, count)) return false;
        offset += count;
    }
    return true;
}

} // namespace aetherkiri::xsystem4
