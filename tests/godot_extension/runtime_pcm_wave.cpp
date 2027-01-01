#include "RuntimePcmWave.h"
#include "RuntimeAudioPreload.h"
#include <cstdio>
#include <stdexcept>
#include <string>
#include <vector>

using aetherkiri::godot_host::RuntimePcmWave;
using Bytes = std::vector<uint8_t>;

#define CHECK(x) do { if (!(x)) { std::fprintf(stderr, "WAV check failed at %d\n", __LINE__); return 1; } } while(false)

static void put32(Bytes &target, size_t offset, uint32_t value) {
    for (int i = 0; i < 4; ++i) target[offset + i] = uint8_t(value >> (8 * i));
}

static void length(Bytes &wav) {
    put32(wav, 4, uint32_t(wav.size() - 8));
}

int main() {
    {
        aetherkiri::godot_host::RuntimeWaveReplay<std::string, int> replay;
        const auto cached = std::string(64, 'a') + ".wav";
        CHECK(replay.cache_file(cached));
        CHECK(!replay.cache_file("bgm.wav") && !replay.cache_file(std::string(64, 'x') + ".wav"));
        CHECK(!replay.cache_file(cached + ".bak") && !replay.cache_file(cached.substr(1)));
        replay.remember(cached, true, 1);
        replay.advance(90); // playing for a long time before the scripted stop
        replay.stopped();
        replay.advance(10);
        CHECK(replay.take(cached, true) == 1);
        CHECK(replay.take(cached, true) == 0);
        replay.remember(cached, true, 2);
        CHECK(!replay.take(cached, false));
        replay.remember(cached, true, 3);
        CHECK(!replay.take("another/" + cached, true) && !replay.take(cached, true));
        replay.remember(cached, false, 4);
        replay.stopped();
        replay.advance(14);
        replay.stopped();
        replay.advance(1);
        CHECK(!replay.take(cached, false));
        replay.remember(cached, true, 5);
        replay.clear();
        CHECK(!replay.take(cached, true));
    }
    {
        aetherkiri::godot_host::RuntimeAudioPreload<std::string, int> preload;
        std::promise<void> gate;
        auto ready = gate.get_future();
        preload.prepare("A", [&](const std::string &key) {
            ready.wait();
            return key == "A" ? 1 : 0;
        });
        preload.prepare("A", [](auto) { return 2; });
        preload.prepare("B", [](auto) { return 3; });
        const auto unrelated = preload.take("B");
        gate.set_value();
        CHECK(unrelated == 0);
        CHECK(preload.take("A") == 1);
        CHECK(preload.take("A") == 0);
        preload.prepare("bad", [](auto) -> int { throw std::runtime_error("read error"); });
        CHECK(preload.take("bad") == 0);
        preload.prepare("A", [](auto) { return 4; });
        preload.clear();
        CHECK(preload.take("A") == 0);
    }
    RuntimePcmWave pcm;
    const Bytes wav{
        'R','I','F','F', 44,0,0,0, 'W','A','V','E', 'f','m','t',' ',
        16,0,0,0, 1,0,2,0, 0x44,0xac,0,0, 0x10,0xb1,2,0,
        4,0,16,0, 'd','a','t','a', 8,0,0,0, 0,0,0,0,0,0,0,0
    };
    auto parse = [&](const Bytes &data, uint64_t reported = 0) {
        return pcm.parse(reported ? reported : data.size(),
            [&](uint32_t offset, uint8_t *out, uint32_t size) {
                if (offset > data.size() || size > data.size() - offset) return false;
                std::memcpy(out, data.data() + offset, size);
                return true;
            });
    };
    CHECK(parse(wav));
    CHECK(pcm.frames() == 2 && pcm.channels == 2 && pcm.rate == 44100 &&
          pcm.bytes == 8 && pcm.offset == 44 && pcm.loop_begin == 0 && pcm.loop_end == 2);
    for (size_t i = 0; i < 44; ++i)
        CHECK(!parse(Bytes(wav.begin(), wav.begin() + i), wav.size()));
    for (auto i : {0,4,8,12,16,20,22,24,28,32,34,36,40}) {
        auto malformed = wav;
        malformed[i] ^= 4;
        CHECK(!parse(malformed));
    }
    CHECK(!parse(wav, 53) && !parse(wav, 0x100000034ull));

    Bytes loop(68);
    std::memcpy(loop.data(), "smpl", 4);
    loop[4] = 60;
    loop[8 + 28] = 1;
    loop[8 + 44] = 1;
    loop[8 + 48] = 2;
    for (auto tag : {"LIST", "cue ", "JUNK", "r64m", "inst", "id3 ", "bext", "_PMX", "iXML", "SAUR",
                     "CDif", "SMED", "ID3 "}) {
        Bytes metadata{0,0,0,0,1,0,0,0,42,0};
        std::memcpy(metadata.data(), tag, 4);
        for (auto pos : {12, 36, 52}) {
            auto data = wav;
            data.insert(data.begin() + pos, loop.begin(), loop.end());
            data.insert(data.begin() + pos, metadata.begin(), metadata.end());
            length(data);
            CHECK(parse(data));
            CHECK(pcm.offset == (pos == 52 ? 44 : 122) && pcm.bytes == 8);
            CHECK(pcm.loop_begin == 1 && pcm.loop_end == 2);
        }
    }
    auto one_shot = wav;
    one_shot.insert(one_shot.end(), {'s','m','p','l',36,0,0,0});
    one_shot.resize(one_shot.size() + 36);
    length(one_shot);
    CHECK(parse(one_shot) && pcm.frames() == 2 && pcm.loop_begin == 0 && pcm.loop_end == 2);
    for (size_t i = 52; i < one_shot.size(); ++i)
        CHECK(!parse(Bytes(one_shot.begin(), one_shot.begin() + i), one_shot.size()));
    for (auto field : {28, 32}) {
        auto bad = one_shot;
        put32(bad, 60 + field, 1);
        CHECK(!parse(bad));
    }
    one_shot.insert(one_shot.end(), loop.begin(), loop.end());
    length(one_shot);
    CHECK(!parse(one_shot));
    auto data = wav;
    data.insert(data.end(), loop.begin(), loop.end());
    length(data);
    for (size_t i = 52; i < data.size(); ++i)
        CHECK(!parse(Bytes(data.begin(), data.begin() + i), data.size()));
    for (auto i : {0,4,8+28,8+32,8+40,8+44,8+48}) {
        auto bad = data;
        bad[52 + i] ^= 4;
        CHECK(!parse(bad));
    }
    data.insert(data.end(), loop.begin(), loop.end());
    length(data);
    CHECK(!parse(data));
    for (auto offset : {12,36}) {
        data = wav;
        data.insert(data.end(), wav.begin() + offset, wav.end());
        length(data);
        CHECK(!parse(data));
    }
    data = wav;
    data.insert(data.end(), {'L','I','S','T',1,0,0,0,42});
    length(data);
    CHECK(!parse(data)); // missing pad byte
    put32(data, 56, 0xffffffffu);
    CHECK(!parse(data));
    data = wav;
    data.resize(50);
    length(data);
    data[40] = 6;
    CHECK(!parse(data));
    data[22] = 1; data[32] = 2; data[28] = 0x88; data[29] = 0x58; data[30] = 1;
    CHECK(parse(data) && pcm.frames() == 3 && pcm.channels == 1);
    data = wav;
    for (int i = 0; i < 65; ++i)
        data.insert(data.end(), {'J','U','N','K',0,0,0,0});
    length(data);
    CHECK(!parse(data));
    data = wav;
    data.insert(data.end(), {'b','e','x','t',0,0,1,0});
    data.resize(data.size() + 65536);
    length(data);
    CHECK(!parse(data));
}
