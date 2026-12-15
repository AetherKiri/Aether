#include "webdav_client.h"

#include <chrono>
#include <fstream>
#include <iostream>
#include <sstream>
#include <thread>

int main(int argc, char **argv) {
    if (argc != 8) return 1;
    std::ifstream pem(argv[7]);
    std::ostringstream roots;
    roots << pem.rdbuf();
    std::string action(argv[1]);
    std::atomic_bool cancel{false};
    std::thread timer;
    if (action == "cancel" || action == "cancel_upload") {
        action = action == "cancel" ? "download" : "upload";
        timer = std::thread([&]() {
            std::this_thread::sleep_for(std::chrono::milliseconds(300));
            cancel = true;
        });
    }
    std::cout << aether::webdav::transfer(action, argv[2], argv[3], "alice", argv[4],
                                         argv[5], argv[6], roots.str(), &cancel);
    if (timer.joinable()) timer.join();
}
