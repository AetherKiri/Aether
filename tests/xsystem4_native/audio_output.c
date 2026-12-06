#include <SDL.h>
#include <stdio.h>
#include "mixer.h"
#include "sts_mixer.h"

static int refill(sts_mixer_sample_t *sample, void *userdata) {
    (void)sample;
    SDL_AtomicSet(userdata, 1);
    return 1;
}

// The host owns main. This stream is consumed only when the real output callback runs.
static bool play_session(void) {
    float silence[512] = {0};
    SDL_atomic_t consumed = {0};
    sts_mixer_stream_t stream = {
        .userdata = &consumed,
        .callback = refill,
        .sample = {.length = SDL_arraysize(silence), .frequency = 44100,
                   .audio_format = STS_MIXER_SAMPLE_FORMAT_FLOAT, .data = silence},
    };
    mixer_init();
    int voice = mixer_stream_play(&stream, 100);
    if (voice >= 0) {
        Uint64 deadline = SDL_GetTicks64() + 3000;
        while (!SDL_AtomicGet(&consumed) && SDL_GetTicks64() < deadline)
            SDL_Delay(10);
        mixer_stream_stop(voice);
    }
    mixer_fini();
    return SDL_AtomicGet(&consumed) != 0;
}

int main(void) {
    for (int session = 1; session <= 2; ++session) {
        if (!play_session()) {
            fprintf(stderr, "System 4 did not consume audio in session %d\n", session);
            return 1;
        }
    }
    return 0;
}
