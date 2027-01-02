#pragma once
#include <cstdlib>
#include <cstring>
#include <dlfcn.h>
#include <string>

// The extension never links to a Python ABI. Only the active entry may own a
// window. Keep each interpreter loaded so its C modules can safely be reused.
struct RenpyInterpreter {
    void *library = nullptr;
    int (*run)(const char *) = nullptr;
    std::string path;
    bool ready = false;

    template <typename T> T symbol(const char *name) const {
        return reinterpret_cast<T>(dlsym(library, name));
    }

    bool initialize_legacy(const std::string &folder, bool builtin) {
        auto home = symbol<void (*)(char *)>("Py_SetPythonHome");
        auto optimize = symbol<int *>("Py_OptimizeFlag");
        auto initialize = symbol<void (*)(int)>("Py_InitializeEx");
        if (!home || !optimize || !initialize) return false;
        if (!builtin) {
            int flags = RTLD_NOW | RTLD_LOCAL;
#ifdef RTLD_DEEPBIND
            // The Python 3 wheel needs global symbols. Prefer this extension's
            // own linked Python 2 library when resolving common C API names.
            flags |= RTLD_DEEPBIND;
#endif
            auto module = dlopen((folder + "/_greenlet.so").c_str(), flags);
            auto append = symbol<int (*)(const char *, void (*)())>("PyImport_AppendInittab");
            auto load = module ? reinterpret_cast<void (*)()>(dlsym(module, "init_greenlet")) : nullptr;
            if (!append || !load || append("greenlet._greenlet", load)) return false;
        }
        *optimize = 1; // The CPython 2 SDK ships its standard library as .pyo.
        home(const_cast<char *>(path.c_str()));
        initialize(0);
        return true;
    }
};

inline int renpy_major(const std::string &sdk) {
    for (int major : {6, 7}) {
        auto suffix = "/legacy/" + std::to_string(major);
        if (sdk.size() >= suffix.size() && sdk.compare(sdk.size() - suffix.size(), suffix.size(), suffix) == 0)
            return major;
    }
    return 8;
}

inline void *renpy_window_property(void *runtime, void *window, const char *key) {
    auto properties = reinterpret_cast<unsigned (*)(void *)>(dlsym(runtime, "SDL_GetWindowProperties"));
    auto pointer = reinterpret_cast<void *(*)(unsigned, const char *, void *)>(dlsym(runtime, "SDL_GetPointerProperty"));
    return properties && pointer ? pointer(properties(window), key, nullptr) : nullptr;
}
