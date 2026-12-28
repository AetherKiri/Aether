#include <cstring>
extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/channel_layout.h>
#include <libavutil/mathematics.h>
#include <libswresample/swresample.h>
#include <libswscale/swscale.h>
}

#if LIBAVCODEC_VERSION_MAJOR != 62 || LIBAVFORMAT_VERSION_MAJOR != 62 || \
    LIBAVUTIL_VERSION_MAJOR != 60 || LIBSWRESAMPLE_VERSION_MAJOR != 6 || \
    LIBSWSCALE_VERSION_MAJOR != 9
#error "LiveMaker's media bindings require FFmpeg 8"
#endif

namespace aether::livemaker {
// NativeAOT calls only this subset of Aether's linked FFmpeg. Do not search
// the game directory for native libraries or expose symbols process-wide.
void *MediaSymbol(const char *name) {
#define LM_SYMBOL(fn) if (std::strcmp(name, #fn) == 0) return reinterpret_cast<void *>(&fn);
#include "livemaker_media_symbols.inc"
#undef LM_SYMBOL
    return nullptr;
}
}
