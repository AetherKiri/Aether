cmake_minimum_required(VERSION 3.28)
project(Tools LANGUAGES CXX)

if (WIN32)
    set(OS_PLATFORM win)
elseif (APPLE)
    set(OS_PLATFORM mac)
elseif (UNIX)
    set(OS_PLATFORM linux)
endif()

set(CMAKE_RUNTIME_OUTPUT_DIRECTORY_RELEASE "${CMAKE_CURRENT_SOURCE_DIR}/bin/${OS_PLATFORM}/rel")
set(CMAKE_RUNTIME_OUTPUT_DIRECTORY_DEBUG "${CMAKE_CURRENT_SOURCE_DIR}/bin/${OS_PLATFORM}/dbg")

# The xp3 tool resolves TVPTransformText/TVPPrefetchText from the
# runtime-neutral transform hook TU owned by this checkout's engine_api
# (Phase 2d); pass its path down to the tool, mirroring the standalone
# krkr2 test suites in tests/CMakeLists.txt.
set(KRKR2_TEXT_TRANSFORM_SOURCE
    "${CMAKE_SOURCE_DIR}/abi/src/TextTransform.cpp")

# The xp3 archive tools live in the krkr2 engine repository (issue #241
# Phase 2); this checkout owns their wiring and the binary output paths.
# Out-of-tree sources need an explicit binary directory; keep it mirroring
# the engine submodule location.
add_subdirectory("${AETHERKIRI_KRKR_DIR}/tools/xp3"
    "${CMAKE_BINARY_DIR}/packages/AetherKrkr/tools/xp3")
add_subdirectory("${AETHERKIRI_KRKR_DIR}/tools/xp3_select"
    "${CMAKE_BINARY_DIR}/packages/AetherKrkr/tools/xp3_select")

if(AETHERKIRI_INTERNAL_ENABLED AND TARGET engine_api AND
   COMMAND aetherinternal_add_catsystem2_probe)
    aetherinternal_add_catsystem2_probe()
endif()

if(AETHERKIRI_BUILD_KRKR_AGENT_HOST)
    find_package(nlohmann_json CONFIG REQUIRED)
    find_package(ZLIB REQUIRED)
    find_package(spdlog CONFIG REQUIRED)
    find_package(Threads REQUIRED)
    add_executable(krkr-agent-host krkr_agent_host.cpp krkr_dap_server.cpp)
    target_compile_features(krkr-agent-host PRIVATE cxx_std_17)
    target_include_directories(krkr-agent-host PRIVATE
        "${CMAKE_SOURCE_DIR}/packages/AetherKrkr/core/common"
        "${CMAKE_SOURCE_DIR}/packages/AetherKrkr/core/base"
        "${CMAKE_SOURCE_DIR}/packages/AetherKrkr/core/tjs2"
        "${CMAKE_BINARY_DIR}/packages/AetherKrkr/core/tjs2/gen"
        "${CMAKE_SOURCE_DIR}/packages/AetherKrkr/core/visual"
        "${CMAKE_SOURCE_DIR}/packages/AetherKrkr/core/visual/impl"
        "${CMAKE_SOURCE_DIR}/packages/AetherKrkr/core/utils"
        "${CMAKE_SOURCE_DIR}/packages/AetherKrkr/core/environ"
        "${CMAKE_SOURCE_DIR}/packages/AetherKrkr/core/environ/win32")
    target_link_libraries(krkr-agent-host PRIVATE
        aether_native_host nlohmann_json::nlohmann_json ZLIB::ZLIB
        spdlog::spdlog Threads::Threads)
    set_target_properties(krkr-agent-host PROPERTIES
        RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/tools"
        RUNTIME_OUTPUT_DIRECTORY_DEBUG "${CMAKE_BINARY_DIR}/tools"
        RUNTIME_OUTPUT_DIRECTORY_RELEASE "${CMAKE_BINARY_DIR}/tools")

    find_package(Python3 COMPONENTS Interpreter REQUIRED)
    add_test(NAME krkr-agent-protocol-contract
        COMMAND "${Python3_EXECUTABLE}"
            "${CMAKE_SOURCE_DIR}/tests/krkr2_native/agent_protocol_contract.py"
            "$<TARGET_FILE:krkr-agent-host>"
            "${CMAKE_SOURCE_DIR}/tests/fixtures/krkr_agent_kag")
    set_tests_properties(krkr-agent-protocol-contract PROPERTIES TIMEOUT 120)

    add_test(NAME krkr-agent-mcp-contract
        COMMAND "${Python3_EXECUTABLE}"
            "${CMAKE_CURRENT_SOURCE_DIR}/tests/test_krkr_agent_mcp.py")
    set_tests_properties(krkr-agent-mcp-contract PROPERTIES
        ENVIRONMENT "KRKR_AGENT_HOST=$<TARGET_FILE:krkr-agent-host>"
        TIMEOUT 120)
endif()
