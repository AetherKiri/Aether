#include "renpy_native.h"

#include <X11/Xlib.h>
#include <cerrno>
#include <charconv>
#include <chrono>
#include <csignal>
#include <cstdio>
#include <cstdlib>
#include <fcntl.h>
#include <filesystem>
#include <string_view>
#include <thread>
#include <unistd.h>
#if defined(__linux__)
#include <sys/prctl.h>
#endif

int main(int argc, char **argv) {
    if (argc != 4) return 2;
    const std::string_view argument(argv[1]);
    uint64_t parent = 0;
    const auto parsed = std::from_chars(argument.data(), argument.data() + argument.size(), parent);
    if (parsed.ec != std::errc{} || parsed.ptr != argument.data() + argument.size() || parent == 0) return 2;
#if defined(__linux__)
    const auto owner = getppid();
    if (owner == 1 || prctl(PR_SET_PDEATHSIG, SIGTERM) < 0 || getppid() != owner) return 2;
#endif
    if (fcntl(STDIN_FILENO, F_SETFL, O_NONBLOCK) < 0) return 2;
    XInitThreads();
    auto *display = XOpenDisplay(nullptr);
    if (!display) return 2;
    // The GTK parent can disappear independently if the shell quits.
    XSetErrorHandler([](Display *, XErrorEvent *) { return 0; });

    namespace fs = std::filesystem;
    const auto bootstrap = fs::path(argv[3]).parent_path() / "embedded.py";
    const auto greenlet = fs::path(argv[2]) / "lib/python3.12/site-packages";
    char *error = nullptr;
    auto *session = aether_renpy_native_open(parent, argv[2], argv[3], bootstrap.c_str(), greenlet.c_str(), &error);
    if (error) {
        std::fprintf(stderr, "%s\n", error);
        std::free(error);
    }
    if (!session) {
        XCloseDisplay(display);
        return 1;
    }

    unsigned int width = 0, height = 0;
    bool paused = false;
    int result = 0;
    while (true) {
        char commands[32];
        const auto received = read(STDIN_FILENO, commands, sizeof(commands));
        if (received == 0 || (received < 0 && errno != EAGAIN && errno != EINTR)) break;
        for (int index = 0; index < received; ++index) {
            const bool pause = commands[index] == 'p';
            if (paused != pause) {
                aether_renpy_native_pause(session, pause);
                paused = pause;
            }
        }
        int x = 0, y = 0;
        unsigned int current_width = 0, current_height = 0, border = 0, depth = 0;
        Window root = 0;
        if (!XGetGeometry(display, parent, &root, &x, &y, &current_width, &current_height, &border, &depth)) break;
        if (current_width != width || current_height != height) {
            width = current_width;
            height = current_height;
            aether_renpy_native_rect(session, 0, 0, 1, 1);
        }
        if (!paused && !aether_renpy_native_step(session)) {
            result = 1;
            break;
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(16));
    }
    aether_renpy_native_close(session);
    XCloseDisplay(display);
    return result;
}
