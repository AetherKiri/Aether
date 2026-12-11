#include "mobile_yuris_flash.h"

#include "clip_playback.h"
#include "save_hash.h"

#include <cmath>

namespace aether::native_host {
namespace {

namespace fs = std::filesystem;

std::string LegacyFlashBank(const fs::path &game, const fs::path &user) {
    if (user.empty()) return {};
    const auto cache = user / "cache/games";
    const auto is_directory = [](const fs::path &path) {
        std::error_code error;
        return fs::is_directory(fs::symlink_status(path, error));
    };

    const auto relative = game.lexically_relative(user);
    const auto identity = !relative.empty() && *relative.begin() != ".."
        ? "user://" + relative.generic_u8string() : game.generic_u8string();
    const auto suffix = "--" + SaveDigest(identity).substr(0, 16);
    fs::path first;
    if (is_directory(cache)) {
        std::error_code error;
        const fs::directory_iterator end;
        for (fs::directory_iterator it(cache, error); !error && it != end; it.increment(error)) {
            const auto name = it->path().filename().u8string();
            const auto bank = it->path() / "flash";
            if (name.size() >= suffix.size() && name.compare(name.size() - suffix.size(), suffix.size(), suffix) == 0 &&
                is_directory(it->path()) && is_directory(bank) && (first.empty() || bank < first)) {
                first = bank;
            }
        }
    }
    if (!first.empty()) return first.u8string();

    const auto hash = SaveDigest(game.generic_u8string());
    for (const auto &old : {cache / hash, user / "yuris" / hash / "cache"}) {
        if (is_directory(old) && is_directory(old / "flash")) return (old / "flash").u8string();
    }
    return {};
}

} // namespace

struct MobileYurisFlash::Audio {
    ~Audio() {
        if (auto current = context.MakeCurrent()) {
            if (source) alDeleteSources(1, &source);
            for (const auto buffer : buffers) {
                if (buffer) alDeleteBuffers(1, &buffer);
            }
        }
    }

    void Open() {
        if (!context.Open()) return;
        const auto current = context.MakeCurrent();
        if (!current) return;
        alGenSources(1, &source);
        alGenBuffers(static_cast<ALsizei>(buffers.size()), buffers.data());
    }

    void Pause() {
        const auto current = context.MakeCurrent();
        if (current && source) alSourcePause(source);
    }

    void Fill(aether_flash_session *session) {
        if (!source || !buffers.back()) return;
        const auto current = context.MakeCurrent();
        if (!current) return;

        ALint processed = 0;
        alGetSourcei(source, AL_BUFFERS_PROCESSED, &processed);
        while (processed-- > 0) {
            ALuint buffer = 0;
            alSourceUnqueueBuffers(source, 1, &buffer);
            Submit(session, buffer);
        }
        while (queued < buffers.size()) {
            Submit(session, buffers[queued++]);
        }
        ALint state = 0;
        alGetSourcei(source, AL_SOURCE_STATE, &state);
        if (state != AL_PLAYING) alSourcePlay(source);
    }

    void Submit(aether_flash_session *session, ALuint buffer) {
        constexpr size_t frames = 1024;
        std::array<float, frames * 2> samples{};
        if (!buffer || !aether_flash_session_audio(session, samples.data(), frames)) return;
        std::array<int16_t, frames * 2> pcm{};
        std::transform(samples.begin(), samples.end(), pcm.begin(), [](float sample) {
            return static_cast<int16_t>(std::lrint(std::clamp(sample, -1.0f, 1.0f) * 32767.0f));
        });
        alBufferData(buffer, AL_FORMAT_STEREO16, pcm.data(), sizeof(pcm), 44100);
        alSourceQueueBuffers(source, 1, &buffer);
    }

    ClipAudioContext context;
    ALuint source = 0;
    std::array<ALuint, 3> buffers{};
    size_t queued = 0;
};

MobileYurisFlash::MobileYurisFlash(engine_handle_t engine, const std::filesystem::path &game,
                                   const std::filesystem::path &cache, const std::filesystem::path &godot_user,
                                   const char *font)
    : engine_(engine), visual_(game, cache / "flash", LegacyFlashBank(game, godot_user), font) {}

MobileYurisFlash::~MobileYurisFlash() = default;

bool MobileYurisFlash::Handle(const PlatformRequest &request) {
    if (request.operation == "yuris.flash.play") {
        Close();
        if (visual_.Open(request.argument)) {
            audio_ = std::make_unique<Audio>();
            audio_->Open();
        } else {
            Fail("result=error&message=flash_playback_unavailable");
        }
    } else if (request.operation == "yuris.flash.pause") {
        visual_.SetPaused(request.argument);
        if (audio_ && visual_.Paused()) audio_->Pause();
    } else if (request.operation == "yuris.flash.stop") {
        Close();
    } else if (request.operation == "yuris.flash.ended") {
        Close();
        engine_submit_platform_response(engine_, "yuris.flash.ended", request.argument.c_str());
    } else {
        return false;
    }
    return true;
}

void MobileYurisFlash::SetGamePaused(bool paused) {
    visual_.SetGamePaused(paused);
    if (audio_ && visual_.Paused()) audio_->Pause();
}

void MobileYurisFlash::Tick(uint32_t elapsed_ms) {
    if (!visual_.Session() || visual_.Paused()) return;
    if (!visual_.Tick(elapsed_ms)) {
        Fail("result=error&message=flash_playback_failed");
        return;
    }
    if (audio_) audio_->Fill(visual_.Session());
}

void MobileYurisFlash::Close() {
    audio_.reset();
    visual_.Close();
}

void MobileYurisFlash::Fail(const char *detail) {
    Close();
    engine_submit_platform_response(engine_, "yuris.flash.ended", detail);
}

} // namespace aether::native_host
