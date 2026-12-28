#include "packed_data.h"
#include <lz4.h>
#include <lzma.h>
#include <algorithm>
#include <cstdio>
#include <fstream>
#include <memory>
#include <stdexcept>
#include <string>
#include <tuple>
#include <vector>

namespace aether::unity {
namespace {
using Bytes = std::vector<uint8_t>;
namespace fs = std::filesystem;

[[noreturn]] void Invalid(const char *message) { throw std::runtime_error(message); }

Bytes Read(std::istream &in, size_t size) {
    Bytes bytes(size);
    if (size && !in.read(reinterpret_cast<char *>(bytes.data()), size)) Invalid("Truncated UnityFS data");
    return bytes;
}

class Reader {
    const Bytes &bytes;
    size_t offset = 0;
public:
    explicit Reader(const Bytes &input) : bytes(input) {}
    uint64_t number(size_t width) {
        if (width > bytes.size() - offset) Invalid("Truncated UnityFS table");
        uint64_t value = 0;
        while (width--) value = (value << 8) | bytes[offset++];
        return value;
    }
    std::string string() {
        const auto first = bytes.begin() + offset;
        const auto end = std::find(first, bytes.end(), 0);
        if (end == bytes.end() || end - first > 4096) Invalid("Invalid UnityFS name");
        offset += (end - first) + 1;
        return {first, end};
    }
    size_t position() const { return offset; }
    size_t remaining() const { return bytes.size() - offset; }
};

Bytes Decode(Bytes input, size_t length, unsigned codec) {
    if (codec == 0) {
        if (input.size() != length) Invalid("Invalid uncompressed UnityFS block");
        return input;
    }
    if (input.empty() || length == 0) Invalid("Empty compressed UnityFS block");
    Bytes output(length);
    if (codec == 2 || codec == 3) {
        int written = LZ4_decompress_safe(reinterpret_cast<const char *>(input.data()),
            reinterpret_cast<char *>(output.data()), static_cast<int>(input.size()), static_cast<int>(length));
        if (written < 0 || static_cast<size_t>(written) != length) Invalid("Invalid UnityFS LZ4 block");
    } else if (codec == 1) {
        if (input.size() <= 5) Invalid("Truncated UnityFS LZMA properties");
        lzma_filter filters[] = {{LZMA_FILTER_LZMA1, nullptr}, {LZMA_VLI_UNKNOWN, nullptr}};
        if (lzma_properties_decode(&filters[0], nullptr, input.data(), 5) != LZMA_OK)
            Invalid("Invalid UnityFS LZMA properties");
        // Unity can omit the LZMA1 end marker. The block table supplies its exact output size.
        auto *options = static_cast<lzma_options_lzma *>(filters[0].options);
        options->ext_flags = LZMA_LZMA1EXT_ALLOW_EOPM;
        lzma_set_ext_size(*options, length);
        filters[0].id = LZMA_FILTER_LZMA1EXT;
        size_t inPos = 5, outPos = 0;
        const bool fits = lzma_raw_decoder_memusage(filters) <= (256ull << 20);
        auto result = fits ? lzma_raw_buffer_decode(filters, nullptr, input.data(), &inPos, input.size(),
                                                    output.data(), &outPos, length) : LZMA_MEMLIMIT_ERROR;
        lzma_filters_free(filters, nullptr);
        if (result != LZMA_OK || outPos != length || inPos != input.size()) Invalid("Invalid UnityFS LZMA block");
    } else {
        Invalid("Unsupported UnityFS compression");
    }
    return output;
}

fs::path Member(std::string name) {
    std::replace(name.begin(), name.end(), '\\', '/');
    fs::path path(name);
    if (name.empty() || path.is_absolute() || name.find(':') != std::string::npos) Invalid("Invalid UnityFS member path");
    for (const auto &part : path) {
        if (part == "." || part == ".." || part.empty()) Invalid("Invalid UnityFS member path");
    }
    return path;
}

struct Block { size_t size, stored; unsigned codec; };
struct Node { uint64_t offset, size; fs::path path; };

void Extract(const fs::path &source, const fs::path &dest) {
    std::ifstream file(source, std::ios::binary);
    const uint64_t fileSize = fs::file_size(source);
    const Bytes bytes = Read(file, std::min<uint64_t>(fileSize, 4096));
    Reader header(bytes);
    if (header.string() != "UnityFS") Invalid("Expected a UnityFS player data file");
    auto format = header.number(4);
    if (format < 6 || format > 8) Invalid("Unsupported UnityFS format");
    header.string();
    const auto version = header.string();
    if (header.number(8) != fileSize) Invalid("Incorrect UnityFS file size");
    const auto packedTable = header.number(4), tableSize = header.number(4), flags = header.number(4);
    if (!(flags & 0x40) || (flags & ~0x3ffu)) Invalid("Unsupported UnityFS directory flags");
    if (packedTable > (64u << 20) || tableSize > (64u << 20)) Invalid("UnityFS directory too large");
    int major = 0, minor = 0, patch = 0;
    std::sscanf(version.c_str(), "%d.%d.%d", &major, &minor, &patch);
    // Older exports use the later alignment flag for encryption instead.
    const bool modernFlags = major > 2022 || (major == 2022 && (minor > 1 || (minor == 1 && patch >= 1))) ||
        (major == 2021 && (minor > 3 || (minor == 3 && patch >= 2))) || (major == 2020 && minor == 3 && patch >= 34);
    if ((flags & 0x200) && !modernFlags) Invalid("Encrypted UnityFS player data");
    const auto align = [](uint64_t value) { return (value + 15) & ~uint64_t(15); };
    uint64_t start = header.position();
    if (format >= 7 || (major == 2019 && minor == 4 && patch >= 15)) start = align(start);
    if (start > fileSize || packedTable > fileSize - start) Invalid("Invalid UnityFS directory extent");
    const bool atEnd = flags & 0x80;
    file.seekg(atEnd ? fileSize - packedTable : start);
    const auto table = Decode(Read(file, packedTable), tableSize, flags & 63);
    Reader directory(table);
    directory.number(8);
    directory.number(8);
    auto count = directory.number(4);
    if (count > directory.remaining() / 10) Invalid("Invalid UnityFS block count");
    std::vector<Block> blocks;
    uint64_t total = 0, stored = 0;
    for (uint64_t i = 0; i < count; ++i) {
        size_t n = directory.number(4), c = directory.number(4);
        auto type = directory.number(2);
        if (n > (256u << 20) || c > (256u << 20) || type & ~0x7fu) Invalid("Unsupported UnityFS block");
        blocks.push_back({n, c, static_cast<unsigned>(type & 63)});
        total += n;
        stored += c;
    }
    if (!atEnd) start += packedTable;
    if (flags & 0x200) start = align(start);
    auto limit = atEnd ? fileSize - packedTable : fileSize;
    if (start > limit || stored > limit - start) Invalid("Invalid UnityFS block extent");
    count = directory.number(4);
    if (count > directory.remaining() / 21 || count > 1000000) Invalid("Invalid UnityFS member count");
    std::vector<Node> nodes;
    for (uint64_t i = 0; i < count; ++i) {
        auto offset = directory.number(8), size = directory.number(8);
        directory.number(4);
        if (offset > total || size > total - offset) Invalid("Invalid UnityFS member extent");
        nodes.push_back({offset, size, Member(directory.string())});
    }
    std::sort(nodes.begin(), nodes.end(), [](const Node &a, const Node &b) {
        return std::tie(a.offset, a.size) < std::tie(b.offset, b.size);
    });
    uint64_t end = 0, allocation = 0;
    for (const auto &node : nodes) {
        if (node.offset < end && node.size) Invalid("Overlapping UnityFS members");
        if (node.size) end = node.offset + node.size;
        allocation += node.size;
    }
    const auto available = fs::space(dest).available;
    if (allocation > available) {
        constexpr uint64_t mib = 1u << 20;
        throw std::runtime_error("Insufficient space to unpack UnityFS data. Need at least " +
            std::to_string((allocation + mib - 1) / mib) + " MiB, " +
            std::to_string(available / mib) + " MiB available.");
    }

    // Create output files first so aliases on a case-insensitive volume are rejected.
    for (const auto &node : nodes) {
        const auto output = dest / node.path;
        fs::create_directories(output.parent_path());
        if (fs::exists(output) || !std::ofstream(output, std::ios::binary)) Invalid("Duplicate or unwritable UnityFS member");
    }
    file.seekg(start);
    size_t next = 0;
    uint64_t offset = 0;
    // Reopening the same filebuf for successive members can leave it
    // unbuffered on Apple libc++. Write each decoded span in bulk and
    // check the final flush before accepting a member.
    std::unique_ptr<std::FILE, decltype(&std::fclose)> output(nullptr, &std::fclose);
    for (const auto &block : blocks) {
        const auto data = Decode(Read(file, block.stored), block.size, block.codec);
        const uint64_t blockEnd = offset + block.size;
        while (next < nodes.size()) {
            const auto &node = nodes[next];
            if (!node.size) { ++next; continue; }
            if (node.offset >= blockEnd) break;
            if (!output) {
                const auto path = dest / node.path;
#ifdef _WIN32
                output.reset(_wfopen(path.c_str(), L"wb"));
#else
                output.reset(std::fopen(path.c_str(), "wb"));
#endif
                if (!output) Invalid("Could not open unpacked UnityFS member");
            }
            const auto from = std::max(offset, node.offset);
            const auto to = std::min(blockEnd, node.offset + node.size);
            const auto count = static_cast<size_t>(to - from);
            if (std::fwrite(data.data() + (from - offset), 1, count, output.get()) != count)
                Invalid("Could not write unpacked UnityFS data");
            if (to < node.offset + node.size) break;
            if (std::fclose(output.release()) != 0) Invalid("Could not finish writing UnityFS member");
            ++next;
        }
        offset = blockEnd;
    }
}
} // namespace

void UnpackPlayerData(const fs::path &bundle, const fs::path &destination) {
    if (!fs::create_directory(destination)) Invalid("UnityFS extraction requires a new directory");
    try {
        Extract(bundle, destination);
        if (!fs::is_regular_file(destination / "globalgamemanagers")) Invalid("UnityFS bundle contains no player data");
    } catch (...) {
        std::error_code ignored;
        fs::remove_all(destination, ignored);
        throw;
    }
}
} // namespace aether::unity
