#include "font_archive.h"

#include <aetherunzip/archive.h>
#include <algorithm>
#include <array>
#include <cctype>
#include <filesystem>
#include <memory>
#include <string>
#include <vector>

namespace {
    bool font_entry(const au_entry &entry) {
        if(entry.kind != AU_ENTRY_FILE || !entry.name || entry.encrypted)
            return false;
        auto extension = std::filesystem::u8path(entry.name).extension().u8string();
        std::transform(extension.begin(), extension.end(), extension.begin(),
                       [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
        return extension == ".otf" || extension == ".ttf" || extension == ".ttc";
    }
}

void ReadMajiroFontArchive(const char *path, void *user, MajiroFontVisitor visit) noexcept {
    try {
        au_context *raw_context = nullptr;
        if(aether_unzip_context_create(&raw_context) != AU_OK)
            return;
        std::unique_ptr<au_context, decltype(&aether_unzip_context_destroy)> context(
            raw_context, aether_unzip_context_destroy);
        au_source *raw_source = nullptr;
        if(aether_unzip_source_file(path, &raw_source) != AU_OK)
            return;
        std::unique_ptr<au_source, decltype(&aether_unzip_source_close)> source(
            raw_source, aether_unzip_source_close);
        auto options = aether_unzip_options_default();
        options.max_entry_bytes = 48 * 1024 * 1024;
        options.max_total_bytes = 128 * 1024 * 1024;
        options.max_entries = 256;
        au_archive *raw_archive = nullptr;
        if(aether_unzip_archive_open(context.get(), source.get(), path, &options, &raw_archive) != AU_OK)
            return;
        std::unique_ptr<au_archive, decltype(&aether_unzip_archive_close)> archive(
            raw_archive, aether_unzip_archive_close);
        const au_entry *entry;
        std::array<uint8_t, 32 * 1024> buffer;
        uint64_t total = 0;
        while(aether_unzip_archive_next_entry(archive.get(), &entry) == AU_OK) {
            if(!font_entry(*entry) || (entry->size_known && entry->size > options.max_entry_bytes))
                continue;
            std::vector<uint8_t> face;
            size_t count = 0;
            au_status status;
            while((status = aether_unzip_archive_read(archive.get(), buffer.data(), buffer.size(), &count)) == AU_OK && count) {
                total += count;
                if(total > options.max_total_bytes || face.size() + count > options.max_entry_bytes)
                    return;
                face.insert(face.end(), buffer.begin(), buffer.begin() + count);
            }
            if((status == AU_OK || status == AU_END) && !face.empty() &&
               (!entry->size_known || face.size() == entry->size))
                visit(user, face.data(), face.size());
        }
    } catch(...) {
        // The accompanying font pack is optional. The game can still use the system font.
    }
}
