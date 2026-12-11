#include "../alicesoft_modifier_input.h"
#include "xsystem4_runtime_provider.h"
#include "lifecycle_fixture.h"
#include <chrono>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <stdexcept>
#include <thread>
#include <vector>

namespace fs = std::filesystem;
using aether::tests::system4::WriteLifecycleFixture;
static const engine_runtime_provider_v1_t *provider;

extern "C" engine_result_t
engine_register_runtime_provider(const engine_runtime_provider_v1_t *value) {
    provider = value;
    return ENGINE_RESULT_OK;
}

static void Require(bool value, const char *message) {
    if(!value)
        throw std::runtime_error(message);
}

int main() {
    const fs::path root = fs::temp_directory_path() /
        ("aether-system4-lifecycle-" +
         std::to_string(
             std::chrono::steady_clock::now().time_since_epoch().count()));
    void *runtime = nullptr;
    try {
        Require(aetherkiri_xsystem4_register_runtime_provider() ==
                    ENGINE_RESULT_OK,
                "Provider registration failed");
        const fs::path game = root / "game";
        fs::create_directories(game);
        std::ofstream(game / "System40.ini")
            << "GameName = \"Lifecycle\"\nCodeName = \"lifecycle.ain\"\n"
               "ViewWidth = 64\nViewHeight = 64\n";
        const std::string saves = (root / "saves").string();
        engine_create_desc_t desc{};
        desc.struct_size = sizeof(desc);
        desc.api_version = ENGINE_API_VERSION;
        desc.writable_path_utf8 = saves.c_str();
        engine_runtime_host_v1_t host{};
        host.struct_size = sizeof(host);
        host.api_version = ENGINE_RUNTIME_PROVIDER_API_VERSION;
        std::vector<std::string> dialogs;
        host.user_data = &dialogs;
        host.platform_request = [](void *data, const char *operation, const char *argument) {
            if(std::string(operation) == "dialog")
                static_cast<std::vector<std::string> *>(data)->emplace_back(argument);
        };
        Require(provider->create(nullptr, &host, &desc, &runtime) ==
                    ENGINE_RESULT_OK,
                "Runtime creation failed");
        const auto check = [&](int code, bool returns, bool fatal) {
            WriteLifecycleFixture(game, code, returns, fatal);
            Require(provider->open_game(runtime, game.string().c_str(),
                                        nullptr) != ENGINE_RESULT_OK,
                    "The fixture must exit before producing a frame");
            const std::string error = provider->get_last_error(runtime);
            const bool normal = error.find("runtime requested termination") !=
                std::string::npos;
            Require(normal == !fatal,
                    (std::string("Incorrect exit classification: ") + error)
                        .c_str());
            Require(!fatal ||
                        error.find("Unimplemented syscall") !=
                            std::string::npos,
                    "The original VM failure diagnostic was lost");
            Require(error.find("Another System 4") == std::string::npos,
                    "Exit retained the VM ownership lock");
            Require(provider->tick(runtime, 16) != ENGINE_RESULT_OK,
                    "An exited session must not keep ticking");
            Require(std::string(provider->get_last_error(runtime)) == error,
                    "Tick replaced the original exit diagnostic");
        };
        for(int code : { 0, 1, 7, -1 }) {
            check(code, false, false);
            check(code, false,
                  true); // Error after a clean exit must stay fatal.
            check(code, true, false); // Returning from main is also completion.
        }
        // A script can prompt before its first frame. The host must keep polling,
        // deliver the prompt once, and remain able to quit while it is visible.
        for(int answer : {0, 1, -1}) {
            dialogs.clear();
            WriteLifecycleFixture(game, 0, false, false, answer < 0 ? 0 : answer);
            Require(provider->open_game(runtime, game.string().c_str(), nullptr) == ENGINE_RESULT_OK,
                    "Opening a game with an initial dialog blocked");
            aether::tests::CheckAliceSoftModifierInput(*provider, runtime);
            Require(provider->tick(runtime, 16) == ENGINE_RESULT_OK &&
                    provider->tick(runtime, 16) == ENGINE_RESULT_OK &&
                    dialogs.size() == 1 &&
                    dialogs.front() == "title=xsystem4&message=Exit%3F%20%26%2B%25&yes_no=1",
                    "Initial dialog missing, duplicated, or incorrectly encoded");
            if(answer < 0)
                break;
            Require(provider->submit_platform_response(runtime, "dialog", "result=invalid") ==
                        ENGINE_RESULT_INVALID_ARGUMENT, "Invalid dialog response accepted");
            const std::string result = "result=" + std::to_string(answer) + "&text=";
            Require(provider->submit_platform_response(runtime, "dialog", result.c_str()) ==
                        ENGINE_RESULT_OK, "Dialog response failed");
            const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(3);
            while(provider->tick(runtime, 1) == ENGINE_RESULT_OK && std::chrono::steady_clock::now() < deadline)
                std::this_thread::sleep_for(std::chrono::milliseconds(1));
            Require(std::string(provider->get_last_error(runtime)) == "System 4 runtime requested termination",
                    "The guest received the wrong dialog response");
        }
        provider->destroy(runtime);
        runtime = nullptr;
        fs::remove_all(root);
        std::cout << "XSYSTEM4_LIFECYCLE_CONTRACT_OK\n";
        return 0;
    } catch(const std::exception &error) {
        if(runtime)
            provider->destroy(runtime);
        fs::remove_all(root);
        std::cerr << "XSYSTEM4_LIFECYCLE_CONTRACT_FAILED: " << error.what()
                  << '\n';
        return 1;
    }
}
