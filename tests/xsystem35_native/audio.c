#include <SDL3/SDL.h>
#include <SDL3_mixer/SDL_mixer.h>
#include <stdio.h>
#include <string.h>

static SDL_AtomicInt music_finished;

static void SDLCALL TrackStopped(void *userdata, MIX_Track *track) {
    (void)userdata;
    (void)track;
    SDL_SetAtomicInt(&music_finished, 1);
}

static bool HasDecoder(const char *name) {
    const int count = MIX_GetNumAudioDecoders();
    for(int i = 0; i < count; i++) {
        const char *decoder = MIX_GetAudioDecoder(i);
        if(decoder && strcmp(decoder, name) == 0)
            return true;
    }
    return false;
}

int main(void) {
    SDL_SetHint(SDL_HINT_AUDIO_DRIVER, "dummy");
    if(!MIX_Init()) {
        fprintf(stderr, "Cannot initialize SDL3_mixer: %s\n", SDL_GetError());
        return 1;
    }
    if(!HasDecoder("MPG123") || (!HasDecoder("VORBIS") && !HasDecoder("STBVORBIS"))) {
        fprintf(stderr, "System35 needs MP3 and Ogg Vorbis decoders\n");
        MIX_Quit();
        return 1;
    }
    const SDL_AudioSpec spec = { SDL_AUDIO_S16LE, 2, 44100 };
    MIX_Mixer *mixer =
        MIX_CreateMixerDevice(SDL_AUDIO_DEVICE_DEFAULT_PLAYBACK, &spec);
    if(!mixer) {
        fprintf(stderr, "Cannot open dummy audio device: %s\n", SDL_GetError());
        MIX_Quit();
        return 2;
    }
    // Four synthetic silent MPEG1 layer III frames, 128 kbps / 44.1 kHz.
    // Exercise the real decoder and mixer without bundling a game audio file.
    Uint8 mp3[417 * 4] = { 0 };
    for(int frame = 0; frame < 4; frame++) {
        Uint8 *header = mp3 + 417 * frame;
        header[0] = 0xff;
        header[1] = 0xfb;
        header[2] = 0x90;
        header[3] = 0x00;
    }
    MIX_Audio *audio =
        MIX_LoadAudio_IO(mixer, SDL_IOFromConstMem(mp3, sizeof(mp3)), true, false);
    MIX_Track *track = MIX_CreateTrack(mixer);
    if(!audio || !track || !MIX_SetTrackAudio(track, audio) ||
       !MIX_SetTrackStoppedCallback(track, TrackStopped, NULL) ||
       !MIX_PlayTrack(track, 0)) {
        fprintf(stderr, "Cannot decode synthetic MP3: %s\n", SDL_GetError());
        return 3;
    }
    // Observe after the short clip normally ends, as can happen after a
    // scheduler stall. Completion must survive a late observer.
    SDL_Delay(200);
    const Uint64 started = SDL_GetTicks();
    while(!SDL_GetAtomicInt(&music_finished) && SDL_GetTicks() - started < 2000)
        SDL_Delay(5);
    if(!SDL_GetAtomicInt(&music_finished)) {
        fprintf(stderr, "MP3 playback did not finish: %s\n", SDL_GetError());
        return 4;
    }
    MIX_SetTrackStoppedCallback(track, NULL, NULL);
    MIX_DestroyTrack(track);
    MIX_DestroyAudio(audio);
    MIX_DestroyMixer(mixer);
    MIX_Quit();
    SDL_QuitSubSystem(SDL_INIT_AUDIO);
    puts("XSYSTEM35_AUDIO_OK");
    return 0;
}
