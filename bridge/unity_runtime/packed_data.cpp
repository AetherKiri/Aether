#include "packed_data.h"
#include <lz4.h>
#include <lzma.h>
#include <algorithm>
#include <cstdio>
#include <cstring>
#include <exception>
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

struct Block { size_t size, stored; unsigned codec; uint64_t offset, position; };
struct Node { uint64_t offset, size; fs::path path; };

// Texture headers describe byte ranges in a stream, sometimes several GiB
// long. Decode only the blocks touched by a read, keeping at most one cached.
struct MemberReader {
    std::ifstream &file;
    const std::vector<Block> &blocks;
    uint64_t start;
    const Node *member = nullptr;
    const Block *cached = nullptr;
    Bytes bytes{};
    std::exception_ptr failure{};
    uint64_t cursor = UINT64_MAX;

    template<class Consume>
    void visit(uint64_t offset, uint64_t length, Consume consume) {
        if (offset > member->size || length > member->size - offset) Invalid("Invalid UnityFS stream read");
        offset += member->offset;
        auto it = std::lower_bound(blocks.begin(), blocks.end(), offset,
            [](const Block &b, uint64_t pos) { return b.offset + b.size <= pos; });
        for (; length; ++it) {
            if (it == blocks.end()) Invalid("Truncated UnityFS stream");
            if (cached != &*it) {
                if (cursor != it->position) file.seekg(start + it->position);
                Bytes().swap(bytes);
                bytes = Decode(Read(file, it->stored), it->size, it->codec);
                cursor = it->position + it->stored;
                cached = &*it;
            }
            const size_t from = offset - it->offset;
            const size_t n = std::min<uint64_t>(length, bytes.size() - from);
            if (n) consume(bytes.data() + from, n);
            offset += n;
            length -= n;
        }
    }

    static int copy(void *ctx, uint64_t offset, void *dst, size_t length) noexcept {
        auto &reader = *static_cast<MemberReader *>(ctx);
        try {
            if (reader.failure || (!dst && length)) Invalid("Invalid UnityFS stream destination");
            auto *out = static_cast<uint8_t *>(dst);
            reader.visit(offset, length, [&](const uint8_t *src, size_t size) {
                std::memcpy(out, src, size);
                out += size;
            });
            return 0;
        } catch (...) {
            reader.failure = std::current_exception();
            return -1;
        }
    }
};

void Extract(const fs::path &source, const fs::path &dest, ConvertStream convert) {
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
        if (n > (256u << 20) || c > (256u << 20) || type & ~0x7fu || (type & 63) > 3)
            Invalid("Unsupported UnityFS block");
        if ((type & 63) ? (!n || !c) : n != c) Invalid("Invalid UnityFS block length");
        blocks.push_back({n, c, static_cast<unsigned>(type & 63), total, stored});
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
    auto candidate = [convert](const Node &node) {
        return convert && node.size >= (32u << 20) && !node.path.has_parent_path() &&
               node.path.extension() == ".resS" && node.path.stem().extension() == ".assets";
    };
    uint64_t end = 0, allocation = 0;
    for (const auto &node : nodes) {
        if (node.offset < end && node.size) Invalid("Overlapping UnityFS members");
        if (node.size) end = node.offset + node.size;
        if (!candidate(node)) allocation += node.size;
    }
    auto requireSpace = [&](uint64_t needed) {
        const auto available = fs::space(dest).available;
        if (needed > available) {
            constexpr uint64_t mib = 1u << 20;
            throw std::runtime_error("Insufficient space to unpack UnityFS data. Need at least " +
                std::to_string((needed + mib - 1) / mib) + " MiB, " +
                std::to_string(available / mib) + " MiB available.");
        }
    };
    requireSpace(allocation);

    // Create output files first so aliases on a case-insensitive volume are rejected.
    for (const auto &node : nodes) {
        const auto output = dest / node.path;
        fs::create_directories(output.parent_path());
        if (fs::exists(output) || !std::ofstream(output, std::ios::binary)) Invalid("Duplicate or unwritable UnityFS member");
    }
    MemberReader reader{file, blocks, start};
    for (const auto &node : nodes) {
        if (!node.size) continue;
        const auto path = dest / node.path;
        reader.member = &node;
        if (candidate(node)) {
            auto assets = path;
            assets.replace_extension();
            // A later sibling is still an empty placeholder. Fall back to
            // ordinary extraction for it and for unsupported stream layouts.
            if (fs::is_regular_file(assets) && fs::file_size(assets)) {
                char reason[512] = {};
                int result = convert(assets.string().c_str(), node.size, allocation, &reader, MemberReader::copy,
                                     reason, sizeof(reason));
                if (reader.failure) std::rethrow_exception(reader.failure);
                if (result < 0) Invalid(*reason ? reason : "Unity texture import failed");
                if (result > 0) {
                    if (!fs::file_size(path)) Invalid("Empty converted Unity texture stream");
                    continue;
                }
            }
            requireSpace(allocation + node.size);
        } else {
            allocation -= node.size;
        }
        std::unique_ptr<std::FILE, decltype(&std::fclose)> output(nullptr, &std::fclose);
#ifdef _WIN32
        output.reset(_wfopen(path.c_str(), L"wb"));
#else
        output.reset(std::fopen(path.c_str(), "wb"));
#endif
        if (!output) Invalid("Could not open unpacked UnityFS member");
        reader.visit(0, node.size, [&](const uint8_t *data, size_t size) {
            if (std::fwrite(data, 1, size, output.get()) != size)
                Invalid("Could not write unpacked UnityFS data");
        });
        if (std::fclose(output.release()) != 0) Invalid("Could not finish writing UnityFS member");
    }
}
} // namespace

void UnpackPlayerData(const fs::path &bundle, const fs::path &destination, ConvertStream convert) {
    if (!fs::create_directory(destination)) Invalid("UnityFS extraction requires a new directory");
    try {
        Extract(bundle, destination, convert);
        if (!fs::is_regular_file(destination / "globalgamemanagers")) Invalid("UnityFS bundle contains no player data");
    } catch (...) {
        std::error_code ignored;
        fs::remove_all(destination, ignored);
        throw;
    }
}
} // namespace aether::unity
