#include "aether/native_host/flash_session.h"
#include "aether/flash_runtime.h"

#include <array>
#include <cmath>
#include <cstdio>
#include <limits>
#include <memory>
#include <new>
#include <vector>

struct aether_flash_session {
    std::unique_ptr<aether_flash, decltype(&aether_flash_close)> player{nullptr, aether_flash_close};
    std::vector<uint8_t> pixels;
    aether_flash_frame frame{};
    std::array<char, 512> error{};
    bool paused = false;

    bool Fail(const char *message)
    {
        std::snprintf(error.data(), error.size(), "%s", message);
        return false;
    }
};

extern "C" bool aether_flash_session_renderer_available(void)
{
    return aether_flash_renderer_available();
}

extern "C" aether_flash_session *aether_flash_session_create(void)
{
    return new (std::nothrow) aether_flash_session;
}

extern "C" void aether_flash_session_destroy(aether_flash_session *session)
{
    delete session;
}

extern "C" bool aether_flash_session_open(aether_flash_session *session, const char *path,
                                          const char *bank, const char *legacy_bank, const char *font)
{
    if (!session) return false;
    session->player.reset();
    session->frame = {};
    session->pixels.clear();
    session->paused = false;
    session->error[0] = '\0';
    session->player.reset(aether_flash_open(path, bank, legacy_bank));
    if (!session->player) return session->Fail(aether_flash_error());
    const auto width = aether_flash_width(session->player.get());
    const auto height = aether_flash_height(session->player.get());
    if (width == 0 || height == 0 || width > std::numeric_limits<uint32_t>::max() / 4 ||
        static_cast<size_t>(width) > std::numeric_limits<size_t>::max() / 4 / height) {
        session->player.reset();
        return session->Fail("Flash returned invalid frame dimensions.");
    }
    try {
        session->pixels.resize(static_cast<size_t>(width) * height * 4);
    } catch (...) {
        session->player.reset();
        return session->Fail("Could not allocate the Flash frame.");
    }
    if (font && *font) aether_flash_font(session->player.get(), font);
    session->frame = {width, height, width * 4, 0};
    if (aether_flash_session_tick(session, 0)) return true;
    session->player.reset();
    session->frame = {};
    return false;
}

extern "C" bool aether_flash_session_tick(aether_flash_session *session, double elapsed_ms)
{
    if (!session || !session->player) return false;
    if (session->paused) return true;
    if (!std::isfinite(elapsed_ms) || elapsed_ms < 0) return session->Fail("Invalid Flash frame timing.");
    if (!aether_flash_tick(session->player.get(), elapsed_ms, session->pixels.data(), session->pixels.size())) {
        return session->Fail(aether_flash_error());
    }
    ++session->frame.serial;
    session->error[0] = '\0';
    return true;
}

extern "C" void aether_flash_session_set_paused(aether_flash_session *session, bool paused)
{
    if (session && session->player && session->paused != paused) {
        aether_flash_pause(session->player.get(), paused);
        session->paused = paused;
    }
}

extern "C" bool aether_flash_session_input(aether_flash_session *session, aether_flash_input_kind kind,
                                           double x, double y, uint32_t code, uint32_t unicode)
{
    if (!session || !session->player || session->paused || !std::isfinite(x) || !std::isfinite(y)) return false;
    if (!aether_flash_input(session->player.get(), kind, x, y, code, unicode)) {
        return session->Fail(aether_flash_error());
    }
    return true;
}

extern "C" bool aether_flash_session_audio(aether_flash_session *session, float *samples, size_t frames)
{
    if (!session || !session->player || session->paused) return false;
    if (!aether_flash_audio(session->player.get(), samples, frames)) return session->Fail(aether_flash_error());
    return true;
}

extern "C" const uint8_t *aether_flash_session_frame(const aether_flash_session *session, aether_flash_frame *frame)
{
    if (!session || !frame || session->frame.serial == 0) return nullptr;
    *frame = session->frame;
    return session->pixels.data();
}

extern "C" const char *aether_flash_session_error(const aether_flash_session *session)
{
    return session && session->error[0] != '\0' ? session->error.data() : nullptr;
}
