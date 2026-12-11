#pragma once

#include <cstdint>
#include <memory>
#include <string>
#include <vector>

struct AVFormatContext;

namespace aether::native_host {

class VideoSubtitles {
public:
    VideoSubtitles();
    ~VideoSubtitles();
    void Open(const char *path, const AVFormatContext &movie, int64_t origin_ms);
    void Close();
    bool Select(int32_t id);
    int32_t Selected() const { return selected_; }
    const char *Tracks() const;
    const char *TextAt(int64_t position_ms);

private:
    struct Track;
    class Reader;
    std::vector<Track> tracks_;
    std::unique_ptr<Reader> reader_;
    std::string tracks_json_;
    std::string caption_;
    int32_t selected_ = 0;
};

} // namespace aether::native_host
