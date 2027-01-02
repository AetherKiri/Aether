// The SDK's SDL 2 or 3 dynamic API keeps the SDK's real pygame Window and
// GL context intact while Aether adopts its native view. No visible SDL window
// is created. Slots follow SDL_dynapi_procs.h in 2.0.20 and 3.4.18.
#include <cstdint>
#include <cstdlib>
#include <dlfcn.h>

// Every SDK has its own dynamic API table. Keep its original functions
// alive when switching between two independently loaded SDL 2 libraries.
struct Adapter {
    void *library;
    void *owned;
    void *owned_context;
    void *(*real_create)(const char *, int, int, int, int, uint32_t);
    void *(*real_context)(void *);
    void (*real_show)(void *);
    void (*real_destroy)(void *);
    uint32_t (*real_flags)(void *);
    void *(*real_focus)();
    void (*real_set_size)(void *, int, int);
    void (*real_raise)(void *);
    int (*real_fullscreen)(void *, uint32_t);
    int (*real_make_current)(void *, void *);
    void (*real_delete_context)(void *);
    void *(*create3)(const char *, int, int, uint64_t);
    void *(*properties3)(uint32_t);
    uint64_t (*flags3)(void *);
    bool (*resize3)(void *, int, int);
    bool (*current3)(void *, void *);
    bool (*delete3)(void *);
    bool (*show3)(void *);
    bool (*raise3)(void *);
    bool (*fullscreen3)(void *, bool);
};
static Adapter adapters[3];
static Adapter *current;
extern "C" __attribute__((visibility("default"))) bool
aether_renpy_sdl_select(void *library) {
    for(auto &item : adapters) {
        if(item.library == library && library) {
            current = &item;
            return true;
        }
    }
    return false;
}
#if defined(__APPLE__)
static void pump_events() {
} // Aether's AppKit loop and input bridge own events.
#endif
static int viewport_width = 960, viewport_height = 540;


static void *create(const char *title, int x, int y, int width, int height,
                    uint32_t flags) {
    current->owned = current->real_create(title, x, y, viewport_width, viewport_height,
                        (flags & ~0x1001u) | 8u); // SDL_WINDOW_HIDDEN
    return current->owned;
}
static void *context(void *window) {
    void *value = current->real_context(window);
    if(value && window == current->owned) {
        current->owned_context = value;
        const char *address = getenv("AETHER_RENPY_NATIVE_ADOPT");
        auto adopt = address
            ? reinterpret_cast<void (*)(void *)>(strtoull(address, nullptr, 10))
            : nullptr;
        if(adopt)
            adopt(window);
    }
    return value;
}
static void show(void *window) {
    if(window != current->owned)
        current->real_show(window);
}
static void raise_window(void *window) {
    if(window != current->owned)
        current->real_raise(window);
}
static int fullscreen(void *window, uint32_t flags) {
    return window == current->owned ? 0 : current->real_fullscreen(window, flags);
}
static void destroy(void *window) {
    if(window == current->owned) {
        current->owned = nullptr;
        current->owned_context = nullptr;
    }
    current->real_destroy(window);
}
static void delete_context(void *context) {
    if(context == current->owned_context)
        current->owned_context = nullptr;
    current->real_delete_context(context);
}
static uint32_t flags(void *window) {
    uint32_t value = current->real_flags(window);
    return window == current->owned ? (value | 4 | 0x200 | 0x400) & ~8 : value;
}
static void *focus() { return current->owned ? current->owned : current->real_focus(); }
static void set_size(void *window, int width, int height) {
    // The adopted view follows Aether's viewport. A game-requested size must
    // not resize only SDL's hidden helper window and desynchronize pointer
    // coordinates from the drawable. Host layout changes use current->real_set_size.
    current->real_set_size(window, window == current->owned ? viewport_width : width,
                  window == current->owned ? viewport_height : height);
}
extern "C" __attribute__((visibility("default"))) void
aether_renpy_sdl_bounds(int width, int height) {
    if(width <= 0 || height <= 0 ||
       (width == viewport_width && height == viewport_height))
        return;
    viewport_width = width;
    viewport_height = height;
    if(current->owned && current->resize3)
        current->resize3(current->owned, width, height);
    else if(current->owned && current->real_set_size)
        current->real_set_size(current->owned, width, height);
}
extern "C" __attribute__((visibility("default"))) bool
aether_renpy_sdl_hook_installed() {
    return current != nullptr;
}
extern "C" __attribute__((visibility("default"))) void
aether_renpy_sdl_activate() {
    if(current->owned && current->owned_context && current->current3) {
        current->current3(nullptr, nullptr);
        current->current3(current->owned, current->owned_context);
    } else if(current->owned && current->owned_context && current->real_make_current) {
        // SDL caches the current context in TLS. Aether restores its context
        // through the native API between ticks, so invalidate that cache first.
        current->real_make_current(nullptr, nullptr);
        current->real_make_current(current->owned, current->owned_context);
    }
}

extern "C" __attribute__((visibility("default"))) int32_t
SDL_DYNAPI_entry(uint32_t version, void *table, uint32_t size) {
    const char *path = getenv("AETHER_RENPY_NATIVE_LIBRARY");
    void *library = path ? dlopen(path, RTLD_NOW | RTLD_NOLOAD) : nullptr;
    if(!library || (version != 1 && version != 2) ||
       size < (version == 2 ? 909 : 524) * sizeof(void *))
        return -1;
    auto original = reinterpret_cast<int32_t (*)(uint32_t, void *, uint32_t)>(
        dlsym(library, "SDL_DYNAPI_entry"));
    if(!original || original(version, table, size))
        return -1;
    auto slots = static_cast<void **>(table);
    if(!aether_renpy_sdl_select(library)) {
        current = nullptr;
        for(auto &item : adapters) {
            if(!item.library) {
                item.library = library;
                current = &item;
                break;
            }
        }
        if(!current)
            return -1;
    }
    if(version == 2) {
        // SDL 3.4.18 SDL_dynapi_procs.h, including varargs entries.
        auto &a = *current;
        a.create3 = reinterpret_cast<decltype(a.create3)>(slots[126]);
        a.properties3 = reinterpret_cast<decltype(a.properties3)>(slots[128]);
        a.real_destroy = reinterpret_cast<decltype(a.real_destroy)>(slots[148]);
        a.real_context = reinterpret_cast<decltype(a.real_context)>(slots[189]);
        a.delete3 = reinterpret_cast<decltype(a.delete3)>(slots[190]);
        a.current3 = reinterpret_cast<decltype(a.current3)>(slots[198]);
        a.real_focus = reinterpret_cast<decltype(a.real_focus)>(slots[399]);
        a.flags3 = reinterpret_cast<decltype(a.flags3)>(slots[539]);
        a.raise3 = reinterpret_cast<decltype(a.raise3)>(slots[691]);
        a.fullscreen3 = reinterpret_cast<decltype(a.fullscreen3)>(slots[876]);
        a.resize3 = reinterpret_cast<decltype(a.resize3)>(slots[892]);
        a.show3 = reinterpret_cast<decltype(a.show3)>(slots[908]);
        slots[126] = reinterpret_cast<void *>(+[](const char *title, int, int, uint64_t flags) {
            return current->owned = current->create3(title, viewport_width, viewport_height, (flags & ~1ull) | 8u);
        });
        slots[128] = reinterpret_cast<void *>(+[](uint32_t props) {
            auto boolean = reinterpret_cast<bool (*)(uint32_t, const char *, bool)>(dlsym(current->library, "SDL_SetBooleanProperty"));
            auto number = reinterpret_cast<bool (*)(uint32_t, const char *, int64_t)>(dlsym(current->library, "SDL_SetNumberProperty"));
            boolean(props, "SDL.window.create.hidden", true);
            boolean(props, "SDL.window.create.fullscreen", false);
            number(props, "SDL.window.create.width", viewport_width);
            number(props, "SDL.window.create.height", viewport_height);
            return current->owned = current->properties3(props);
        });
        slots[148] = reinterpret_cast<void *>(destroy);
        slots[189] = reinterpret_cast<void *>(context);
        slots[190] = reinterpret_cast<void *>(+[](void *ctx) {
            if(ctx == current->owned_context)
                current->owned_context = nullptr;
            return current->delete3(ctx);
        });
        slots[399] = reinterpret_cast<void *>(focus);
        slots[539] = reinterpret_cast<void *>(+[](void *w) -> uint64_t {
            auto flags = current->flags3(w);
            return w == current->owned ? (flags | 0x600u) & ~9ull : flags;
        });
#if defined(__APPLE__)
        slots[681] = reinterpret_cast<void *>(pump_events);
#endif
        slots[691] = reinterpret_cast<void *>(+[](void *w) { return w == current->owned || current->raise3(w); });
        slots[876] = reinterpret_cast<void *>(+[](void *w, bool full) { return w == current->owned || current->fullscreen3(w, full); });
        slots[892] = reinterpret_cast<void *>(+[](void *w, int x, int y) {
            return current->resize3(w, w == current->owned ? viewport_width : x, w == current->owned ? viewport_height : y);
        });
        slots[908] = reinterpret_cast<void *>(+[](void *w) { return w == current->owned || current->show3(w); });
        return 0;
    }
#if defined(__APPLE__)
    // SDL_PumpEvents is slot 75 in the macOS 2.0.20 ABI.
    slots[75] = reinterpret_cast<void *>(pump_events);
#endif
    current->real_create = reinterpret_cast<decltype(current->real_create)>(slots[470]);
    slots[470] = reinterpret_cast<void *>(create);
    current->real_context = reinterpret_cast<decltype(current->real_context)>(slots[515]);
    slots[515] = reinterpret_cast<void *>(context);
    current->real_make_current =
        reinterpret_cast<decltype(current->real_make_current)>(slots[516]);
    current->real_delete_context =
        reinterpret_cast<decltype(current->real_delete_context)>(slots[523]);
    slots[523] = reinterpret_cast<void *>(delete_context);
    current->real_show = reinterpret_cast<decltype(current->real_show)>(slots[489]);
    slots[489] = reinterpret_cast<void *>(show);
    current->real_raise = reinterpret_cast<decltype(current->real_raise)>(slots[491]);
    slots[491] = reinterpret_cast<void *>(raise_window);
    current->real_fullscreen = reinterpret_cast<decltype(current->real_fullscreen)>(slots[495]);
    slots[495] = reinterpret_cast<void *>(fullscreen);
    current->real_flags = reinterpret_cast<decltype(current->real_flags)>(slots[474]);
    slots[474] = reinterpret_cast<void *>(flags);
    current->real_focus = reinterpret_cast<decltype(current->real_focus)>(slots[175]);
    slots[175] = reinterpret_cast<void *>(focus);
    current->real_destroy = reinterpret_cast<decltype(current->real_destroy)>(slots[505]);
    slots[505] = reinterpret_cast<void *>(destroy);
    current->real_set_size = reinterpret_cast<decltype(current->real_set_size)>(slots[482]);
    slots[482] = reinterpret_cast<void *>(set_size);

    return 0;
}
