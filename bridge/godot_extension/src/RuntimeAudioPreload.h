#pragma once

#include <chrono>
#include <future>
#include <string_view>
#include <utility>

namespace aetherkiri::godot_host {

// Keep one immutable PCM buffer across a short fade / silence / restart.
// Playback positions belong to players, but the loop mode belongs to the
// shared stream. Never change it under a fading player.
template <typename Key, typename Stream>
class RuntimeWaveReplay {
public:
    static bool cache_file(std::string_view name) {
        return name.size() == 68 && name.substr(64) == ".wav" &&
               name.substr(0, 64).find_first_not_of("0123456789abcdef") == std::string_view::npos;
    }

    void remember(const Key &path, bool loop, const Stream &stream) {
        key_ = path;
        loop_ = loop;
        stream_ = stream;
        remaining_ = 0;
    }

    void stopped() {
        if (remaining_ == 0) remaining_ = 15;
    }

    void advance(double seconds) {
        if (remaining_ > 0 && (remaining_ -= seconds) <= 0) clear();
    }

    Stream take(const Key &path, bool loop) {
        Stream match{};
        if (loop == loop_ && key_ == path) match = stream_;
        clear();
        return match;
    }

    void clear() {
        key_ = Key{};
        stream_ = Stream{};
        remaining_ = 0;
    }

private:
    Key key_{};
    Stream stream_{};
    bool loop_ = false;
    double remaining_ = 0;
};

// Single-consumer, single-use streams. Never share an active player's mutable
// loop settings, and never wait for a different track on the playback path.
template <typename Key, typename Stream>
class RuntimeAudioPreload {
public:
    template <class Load>
    void prepare(const Key &key, Load load) {
        if (pending_.valid()) {
            if (key == key_ || pending_.wait_for(std::chrono::seconds(0)) != std::future_status::ready)
                return;
            clear();
        }
        try {
            key_ = key;
            pending_ = std::async(std::launch::async, std::move(load), key);
        } catch (const std::system_error &) {
            // Thread creation is optional. Use the normal loader at play time.
        }
    }

    Stream take(const Key &key) {
        if (!pending_.valid() || key != key_)
            return {};
        try {
            return pending_.get();
        } catch (const std::exception &) {
            return {};
        }
    }

    // Drain before the host or its cache is torn down.
    void clear() {
        pending_ = {};
        key_ = Key{};
    }

private:
    Key key_{};
    std::future<Stream> pending_;
};

} // namespace aetherkiri::godot_host
