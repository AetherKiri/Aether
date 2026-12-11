#include "aether/native_host/video_catalog.h"

#include <chrono>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <memory>
#include <stdexcept>

#include <nlohmann/json.hpp>

namespace {
namespace fs = std::filesystem;
using nlohmann::json;

struct Fixture {
    fs::path root = fs::temp_directory_path() /
        ("aether-video-catalog-" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));

    Fixture() { fs::create_directories(root); }
    ~Fixture()
    {
        std::error_code error;
        fs::remove_all(root, error);
    }
};

void expect(bool condition, const char *message)
{
    if (!condition) {
        throw std::runtime_error(message);
    }
}

json query(const fs::path &root, const char *relative, aether_video_query mode,
           decltype(&aether_video_catalog) catalog = aether_video_catalog)
{
    std::unique_ptr<char, decltype(&aether_video_catalog_free)> result(
        catalog(root.u8string().c_str(), relative, mode), aether_video_catalog_free);
    return result ? json::parse(result.get()) : json();
}

json entry(const json &entries, const char *relative)
{
    for (const auto &item : entries) {
        if (item.at("relative") == relative) {
            return item;
        }
    }
    return nullptr;
}
} // namespace

int main()
{
    try {
        Fixture fixture;
        const auto &root = fixture.root;
        fs::create_directories(root / "Season 1" / "Other");
        fs::create_directory(root / ".hidden");
        std::ofstream(root / "Episode 2.MP4").put('x');
        std::ofstream(root / "Season 1" / "Episode 10.MkV").put('x');
        std::ofstream(root / "Season 1" / "Other" / fs::u8path(u8"番外篇.WMV")).put('x');
        std::ofstream(root / ".hidden" / "Hidden.mp4").put('x');
        std::ofstream(root / ".secret.mp4").put('x');
        std::ofstream(root / "Episode 2.srt").put('x');
        std::ofstream(root / "Season 1" / "Game.SwF").put('x');
        std::ofstream(root / ".hidden" / "Hidden.swf").put('x');

        const auto sources = query(root, "", AETHER_VIDEO_LIST);
        expect(sources.size() == 2, "The root lists only visible videos and immediate folders");
        const auto video = entry(sources, "Episode 2.MP4");
        expect(video.at("name") == "Episode 2" && video.at("modified").get<int64_t>() > 0,
               "A video has a basename and Unix modification time");
        expect(entry(sources, "Season 1").at("isDirectory") == true, "Folders keep their identity");
        expect(query(root, "Episode 2.srt", AETHER_VIDEO_INSPECT).empty(), "Subtitles are separate from videos");

        const auto search = query(root, "", AETHER_VIDEO_SEARCH);
        expect(search.size() == 4, "Recursive search adds videos inside folders, preserving immediate folders");
        expect(entry(search, u8"Season 1/Other/番外篇.WMV").at("name") == u8"番外篇",
               "UTF-8 filenames and uppercase WMV are recognized");
        expect(query(root, "Season 1", AETHER_VIDEO_LIST).size() == 2, "A folder can be browsed on its own");
        expect(query(root, "../", AETHER_VIDEO_LIST).is_null(), "Parent traversal stays out of the catalog");
        expect(query(root, ".hidden", AETHER_VIDEO_LIST).is_null(), "A hidden path cannot be browsed directly");
        expect(query(root, root.u8string().c_str(), AETHER_VIDEO_LIST).is_null(), "Relative paths cannot be absolute");

        const auto standalone = query(root / "Episode 2.MP4", "", AETHER_VIDEO_INSPECT);
        expect(standalone.size() == 1 && standalone[0].at("relative") == "",
               "Files can be imported individually");
        const auto flash = query(root, "", AETHER_VIDEO_SEARCH, aether_flash_catalog);
        expect(flash.size() == 2 && !entry(flash, "Season 1/Game.SwF").is_null(),
               "Flash uses the dedicated case-insensitive SWF detector and skips hidden paths");
        expect(query(root / "Season 1" / "Game.SwF", "", AETHER_VIDEO_INSPECT, aether_flash_catalog).size() == 1,
               "A single SWF can be imported");
        expect(query(root, "Episode 2.MP4", AETHER_VIDEO_INSPECT, aether_flash_catalog).empty(),
               "Video files do not enter the Flash catalog");
        expect(entry(search, "Season 1/Game.SwF").is_null(), "SWF files do not enter the video catalog");
        std::error_code error;
        fs::create_directory_symlink(root, root / "Season 1" / "Loop", error);
        if (!error) {
            const auto linked_search = query(root, "", AETHER_VIDEO_SEARCH);
            expect(linked_search.size() == search.size() && entry(linked_search, "Season 1/Loop").is_null(),
                   "Search skips directory symlinks");
            expect(query(root, "Season 1/Loop", AETHER_VIDEO_LIST).is_null(), "A symlink directory cannot be opened");
        }
        return 0;
    } catch (const std::exception &error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
