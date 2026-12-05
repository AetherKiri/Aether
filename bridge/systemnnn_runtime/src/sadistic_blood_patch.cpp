#include "sadistic_blood_patch.h"

#include "AetherResourceCache.h"
#include "nnn/archive.hpp"
#include "nnn/game_config.hpp"

#include <algorithm>
#include <cerrno>
#include <fstream>
#include <iconv.h>
#include <map>
#include <set>
#include <string_view>
#include <system_error>
#include <unordered_map>
#include <unistd.h>

namespace aether::systemnnn {
namespace {
namespace fs = std::filesystem;
using Bytes = std::vector<uint8_t>;
using Files = std::map<std::string, Bytes>;

constexpr auto patch_name = "SaDisticBlooD_chs.0110.exe";
constexpr auto patch_digest = "b43710e202a4f056187d72b6525d283a619d954dae5be28eaf5f6147d0a5902c";
constexpr size_t patch_size = 13355520;

[[noreturn]] void Invalid(const char *detail) {
    throw std::runtime_error(std::string("SaDistic BlooD patch: ") + detail);
}

uint32_t Read32(const Bytes &data, size_t offset) {
    if (offset > data.size() || data.size() - offset < 4) Invalid("truncated data");
    return uint32_t(data[offset]) | (uint32_t(data[offset + 1]) << 8) |
           (uint32_t(data[offset + 2]) << 16) | (uint32_t(data[offset + 3]) << 24);
}

void Append32(Bytes &data, uint32_t value) {
    for (unsigned shift = 0; shift < 32; shift += 8) data.push_back(uint8_t(value >> shift));
}

void Invert(Bytes &bytes) {
    for (auto &value : bytes) value ^= 0xff;
}

Files ReadResources(const Bytes &exe) {
    // These offsets identify the resource index of the verified 0110 executable.
    // Each index entry has a UTF-16 path RVA, a data RVA, a size and a flags word.
    constexpr size_t table = 0x375e90;
    constexpr uint32_t section_rva = 0x1dd000;
    constexpr size_t section_raw = 0x1c0800;
    constexpr size_t section_size = 0x909294;
    const auto offset = [](uint32_t rva, size_t size) {
        if (rva < section_rva || rva - section_rva > section_size ||
            size > section_size - (rva - section_rva)) Invalid("resource outside the data section");
        return section_raw + (rva - section_rva);
    };
    const uint32_t key = Read32(exe, table + 16); // The first entry's zero flags word.
    const auto mask = [key](size_t index) {
        const unsigned shift = unsigned(index % 32);
        return (shift ? (key << shift) | (key >> (32 - shift)) : key) + uint32_t(index);
    };
    const auto count = Read32(exe, table) ^ key;
    if (count != 86) Invalid("unexpected resource count");
    Files files;
    for (size_t i = 0; i < count; ++i) {
        const auto entry = table + 4 + i * 16;
        const auto name_rva = Read32(exe, entry) ^ key;
        const auto data_rva = Read32(exe, entry + 4) ^ key;
        const auto size = Read32(exe, entry + 8) ^ key;
        if ((Read32(exe, entry + 12) ^ key) != 0) Invalid("unsupported resource flags");
        if (!data_rva && !size) continue; // Directory entry.
        std::string name;
        for (size_t j = 0; j < 128; ++j) {
            const auto at = offset(name_rva + uint32_t(2 * j), 2);
            const auto value = uint16_t((exe[at] | (uint32_t(exe[at + 1]) << 8)) ^ mask(j));
            if (!value) break;
            if (value >= 0x80 || j == 127) Invalid("invalid resource filename");
            name.push_back(char(value));
        }
        std::replace(name.begin(), name.end(), '\\', '/');
        const auto path = fs::path(name);
        if (nnn::resource::normalize_cp932_path(name).empty() ||
            (path.begin()->string() != "spt" && path.begin()->string() != "init2" && path.begin()->string() != "dwq"))
            Invalid("invalid resource path");
        const auto at = offset(data_rva, size);
        Bytes data(size);
        for (size_t j = 0; j < size; ++j) data[j] = exe[at + j] ^ uint8_t(mask(j));
        if (!files.emplace(name, std::move(data)).second) Invalid("duplicate resource");
    }
    return files;
}

class CharacterPair {
public:
    CharacterPair(const char *to, const char *from) : codec_(iconv_open(to, from)) {
        if (codec_ == (iconv_t)-1) Invalid("cannot initialize the text converter");
    }
    ~CharacterPair() { iconv_close(codec_); }
    CharacterPair(const CharacterPair &) = delete;
    CharacterPair &operator=(const CharacterPair &) = delete;

    uint16_t Convert(uint16_t bytes) const {
        char input[] = {char(bytes >> 8), char(bytes)};
        char output[2]{};
        char *in = input, *out = output;
        size_t left = sizeof(input), room = sizeof(output);
        if (iconv(codec_, &in, &left, &out, &room) == size_t(-1) || left || room) return 0;
        return uint16_t((uint16_t(uint8_t(output[0])) << 8) | uint8_t(output[1]));
    }

private:
    iconv_t codec_;
};

class TextConverter {
public:
    void Convert(uint8_t *text, size_t length, bool configuration = false) {
        auto &pairs = configuration ? configuration_pairs_ : script_pairs_;
        for (size_t i = 0; i < length; ++i) {
            if (text[i] < 0x80) continue;
            if (length - i < 2) Invalid("incomplete GBK character");
            const uint16_t gbk = uint16_t((uint16_t(text[i]) << 8) | text[i + 1]);
            auto found = pairs.find(gbk);
            if (found == pairs.end()) found = pairs.emplace(gbk, Encode(gbk, configuration)).first;
            text[i] = uint8_t(found->second >> 8);
            text[++i] = uint8_t(found->second);
        }
    }

    Bytes Mapping() const {
        Bytes data;
        data.reserve(characters_.size() * 2);
        for (const auto character : characters_) {
            data.push_back(uint8_t(character));
            data.push_back(uint8_t(character >> 8));
        }
        return data;
    }

private:
    uint16_t Encode(uint16_t gbk, bool configuration) {
        const auto unicode = gbk_to_unicode_.Convert(gbk);
        if (!unicode) Invalid("invalid GBK character");
        const auto sjis = unicode_to_sjis_.Convert(unicode);
        if (sjis && sjis_to_unicode_.Convert(sjis) == unicode) return sjis;

        const auto index = indices_.emplace(unicode, characters_.size()).first->second;
        if (index == characters_.size()) {
            if (index >= 59 * 58) Invalid("too many characters for sjis_ext.bin");
            characters_.push_back(unicode);
        }
        // Emberfall uses the classic 59-slot layout for configuration text and
        // the 58-slot layout for story text, where comma is also reserved.
        const size_t columns = configuration ? 59 : 58;
        const auto row = index / columns;
        auto low = index % columns + 1;
        for (const unsigned reserved : {9U, 10U, 13U, 32U, 44U})
            if (!(configuration && reserved == 44) && low >= reserved) ++low;
        const auto high = row < 31 ? 0x81 + row : 0xe0 + row - 31;
        return uint16_t((high << 8) | low);
    }

    CharacterPair gbk_to_unicode_{"UTF-16BE", "GBK"};
    CharacterPair unicode_to_sjis_{"CP932", "UTF-16BE"};
    CharacterPair sjis_to_unicode_{"UTF-16BE", "CP932"};
    std::unordered_map<uint16_t, uint16_t> script_pairs_, configuration_pairs_;
    std::unordered_map<uint16_t, size_t> indices_;
    std::vector<uint16_t> characters_;
};

void ConvertScript(Bytes &script, TextConverter &text) {
    Invert(script);
    const auto word = [&](size_t index) { return Read32(script, index * 4); };
    const auto message_table = word(5), string_table = word(7), constants = word(18);
    if (word(0) != 32 || word(1) != 0x66660001 || word(2) != 0x55550001 ||
        message_table < 36 || string_table <= message_table + 4 ||
        constants <= string_table + 4 || constants > script.size() / 4) Invalid("unexpected SPT layout");

    const auto convert_entry = [&](size_t index, size_t table, size_t count, size_t end) {
        if (count > end - table || index >= count) Invalid("invalid SPT text index");
        const size_t address = word(table + index);
        if (address < table + count || address >= end) Invalid("invalid SPT text offset");
        auto *begin = script.data() + address * 4;
        auto *limit = script.data() + end * 4;
        auto *terminator = std::find(begin, limit, uint8_t(0));
        if (terminator == limit) Invalid("unterminated SPT text");
        text.Convert(begin, size_t(terminator - begin));
    };
    for (size_t i = 0; i < word(4); ++i) convert_entry(i, message_table, word(4), string_table - 4);

    // SELECT references display strings in the same table as filenames and
    // engine keys. Follow its indices and leave other string bytes in CP932.
    std::set<uint32_t> choices;
    for (size_t pc = word(0), end = message_table - 4; pc < end;) {
        const auto size = word(pc);
        if (size < 3 || size > end - pc) Invalid("invalid SPT record");
        if (word(pc + 1) == 0x66660006 && word(pc + 2) == 0x22220006) {
            if (size < 5) Invalid("invalid SPT selection");
            const auto options = word(pc + 3);
            const auto prompts = options == size - 5 ? 0 : word(pc + size - 1);
            if (options > size - 5 || prompts > size - 5 - options) Invalid("invalid SPT selection");
            for (size_t i = 0; i < options + prompts; ++i) choices.insert(word(pc + 4 + i));
        }
        pc += size;
    }
    for (const auto i : choices) convert_entry(i, string_table, word(6), constants - 4);
    Invert(script);
}

void ConvertFields(Bytes &bytes, TextConverter &text, std::initializer_list<std::string_view> fields) {
    Invert(bytes);
    const std::string_view config(reinterpret_cast<const char *>(bytes.data()), bytes.size());
    for (size_t start = 0; start < config.size();) {
        const auto end = std::min(config.find_first_of("\r\n", start), config.size());
        const auto last = config.find_first_of(" \t", start);
        if (last < end && std::find(fields.begin(), fields.end(), config.substr(start, last - start)) != fields.end())
            text.Convert(bytes.data() + last + 1, end - last - 1, true);
        start = end + 1;
    }
    Invert(bytes);
}

void PackGraphics(Files &files, std::set<std::string> &replaced, const fs::path &root) {
    const auto game_file = nnn::game_config::find(root, "init", "game.xtx");
    auto game = nnn::game_config::read_text(game_file);
    const auto field = game.find("dwqPackLevel ");
    if (field == std::string::npos) Invalid("missing dwqPackLevel");
    const auto value = game.find_first_not_of(" \t", field + sizeof("dwqPackLevel") - 1);
    const auto end = game.find_first_of(" \t\r\n", value);
    if (value == std::string::npos) Invalid("missing dwqPackLevel value");
    const auto level = std::stoi(game.substr(value, end - value));
    if (level < 0 || level >= 99) Invalid("invalid dwqPackLevel");
    game.replace(value, end - value, std::to_string(level + 1));
    const bool encrypted = nnn::game_config::ascii_lower(game_file.extension().u8string()) == ".fxf";
    Bytes config(game.begin(), game.end());
    if (encrypted) Invert(config);
    files.emplace(encrypted ? "init2/game.fxf" : "init/game.xtx", std::move(config));

    // A PC slot can refer to an explicitly grouped image. Use indexed packs
    // at the next level so both ordinary image loads and slot restores see it.
    for (const auto group : {"sys", "ta"}) {
        const std::string prefix = std::string("dwq/") + group + '/';
        Bytes names, name_offsets, offsets, pack;
        uint32_t count = 0;
        for (auto item = files.lower_bound(prefix); item != files.end() && item->first.compare(0, prefix.size(), prefix) == 0;) {
            const auto name = fs::path(item->first).stem().string();
            Append32(name_offsets, uint32_t(names.size()));
            Append32(offsets, uint32_t(pack.size()));
            names.insert(names.end(), name.begin(), name.end());
            names.push_back(0);
            pack.insert(pack.end(), item->second.begin(), item->second.end());
            replaced.insert(item->first);
            item = files.erase(item);
            ++count;
        }
        Bytes table;
        Append32(table, count);
        for (const auto *part : {&name_offsets, &offsets, &names}) table.insert(table.end(), part->begin(), part->end());
        const auto status = nnn::archive::parse_gtb(table, pack.size()).status;
        if (!status) throw std::runtime_error(status.detail);
        const auto stem = std::string("dwq/") + group + std::to_string(level);
        files.emplace(stem + ".gtb", std::move(table));
        files.emplace(stem + ".gpk", std::move(pack));
    }
}

void LinkBase(const fs::path &source, const fs::path &target, const std::string &prefix,
              const std::set<std::string> &replaced) {
    for (const auto &entry : fs::directory_iterator(source)) {
        const auto name = entry.path().filename();
        const auto key = nnn::game_config::ascii_lower(name.u8string());
        if (replaced.count(prefix + key)) continue;
        // These directories hold patched data or an engine-generated save
        // layout. Mirror their directory entries so writes stay in the cache.
        const bool merge = prefix.empty() && (key == "init" || key == "init2" || key == "spt" || key == "dwq");
        const bool graphics = prefix.compare(0, 4, "dwq/") == 0 && !entry.is_symlink();
        if (entry.is_directory() && (merge || graphics)) {
            const auto directory = target / key;
            fs::create_directory(directory);
            LinkBase(entry.path(), directory, prefix + key + '/', replaced);
        } else if ((prefix == "init/" || prefix == "init2/") && key == "emberfall-system.cfg" &&
                   !entry.is_symlink() && entry.is_regular_file()) {
            fs::copy_file(entry.path(), target / name);
        } else if (entry.is_directory() || entry.is_regular_file()) {
            fs::create_symlink(entry.path(), target / name);
        }
    }
}
} // namespace

std::unique_ptr<SadisticBloodPatch> SadisticBloodPatch::Prepare(const fs::path &game, const fs::path &cache) {
    if (!nnn::resource::find_file(game, "sjis_ext.bin").empty()) return {};
    const auto file = nnn::resource::find_file(game, patch_name);
    if (file.empty() || fs::file_size(file) != patch_size) return {};
    std::ifstream input(file, std::ios::binary);
    Bytes exe(patch_size);
    if (!input.read(reinterpret_cast<char *>(exe.data()), exe.size()) ||
        input.peek() != std::ifstream::traits_type::eof() || input.bad()) Invalid("cannot read executable");
    if (aether::cache::Digest(exe) != patch_digest) return {};

    auto files = ReadResources(exe);
    TextConverter text;
    ConvertScript(files.at("spt/SDB_S01.spt"), text);
    auto &names = files.at("spt/namecol.xtx");
    text.Convert(names.data(), names.size());
    ConvertFields(files.at("init2/config.fxf"), text, {"windowMessage1", "windowMessage2", "nameWindowMessage"});
    ConvertFields(files.at("init2/selectmessage.fxf"), text, {"backlogMessage"});
    ConvertFields(files.at("init2/backlog.fxf"), text, {"barMessage", "firstMessage1"});
    ConvertFields(files.at("init2/mainControl.fxf"), text, {"windowTitle"});
    files.emplace("sjis_ext.bin", text.Mapping());

    const auto sc = nnn::archive::parse_gtb(files.at("dwq/sc0.gtb"), files.at("dwq/sc0.gpk").size()).status;
    if (!sc) throw std::runtime_error(sc.detail);
    std::set<std::string> replaced;
    PackGraphics(files, replaced, game);
    for (const auto &file : files) replaced.insert(nnn::game_config::ascii_lower(file.first));

    const auto parent = cache.empty() ? fs::temp_directory_path() : cache;
    fs::create_directories(parent);
    auto pattern = (fs::canonical(parent) / "aether-systemnnn-XXXXXX").string();
    auto patch = std::make_unique<SadisticBloodPatch>();
    if (!mkdtemp(pattern.data())) throw std::system_error(errno, std::generic_category(), "Create SystemNNN patch cache");
    patch->root_ = std::move(pattern);
    LinkBase(game, patch->root_, {}, replaced);
    for (const auto &[name, bytes] : files) {
        const auto path = patch->root_ / name;
        fs::create_directories(path.parent_path());
        std::ofstream output(path, std::ios::binary);
        output.write(reinterpret_cast<const char *>(bytes.data()), bytes.size());
        output.close();
        if (!output) Invalid("cannot write a cached resource");
    }
    return patch;
}

SadisticBloodPatch::~SadisticBloodPatch() {
    if (root_.empty()) return;
    std::error_code error;
    fs::remove_all(root_, error);
}

} // namespace aether::systemnnn
