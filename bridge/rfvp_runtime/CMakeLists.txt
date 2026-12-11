cmake_minimum_required(VERSION 3.28)
project(aether_rfvp_runtime LANGUAGES CXX)

get_filename_component(AETHERKIRI_RFVP_PROJECT_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../.." ABSOLUTE)
if(NOT AETHERKIRI_RFVP_DIR)
    set(AETHERKIRI_RFVP_DIR "${AETHERKIRI_RFVP_PROJECT_ROOT}/packages/rfvp")
endif()
if(NOT EXISTS "${AETHERKIRI_RFVP_DIR}/crates/rfvp/Cargo.toml")
    message(FATAL_ERROR "Initialize packages/rfvp with git submodule update --init packages/rfvp")
endif()
if(ANDROID OR EMSCRIPTEN OR WEB)
    message(FATAL_ERROR "The embedded rfvp provider currently targets native Apple and desktop builds only")
endif()
find_program(RFVP_CARGO cargo REQUIRED)
find_program(RFVP_RUSTC rustc REQUIRED)
execute_process(COMMAND "${RFVP_RUSTC}" -vV OUTPUT_VARIABLE rust_version COMMAND_ERROR_IS_FATAL ANY)
string(REGEX MATCH "host: ([^\n]+)" unused "${rust_version}")
set(AETHERKIRI_RFVP_RUST_TARGET "${CMAKE_MATCH_1}" CACHE STRING "Rust target triple for rfvp")
if(APPLE AND CMAKE_OSX_ARCHITECTURES)
    list(LENGTH CMAKE_OSX_ARCHITECTURES arch_count)
    if(NOT arch_count EQUAL 1)
        message(FATAL_ERROR "Build rfvp once per architecture before combining universal libraries")
    endif()
    if(IOS)
        string(TOLOWER "${CMAKE_OSX_SYSROOT}" rfvp_apple_sdk)
        if(rfvp_apple_sdk MATCHES "iphonesimulator")
            if(CMAKE_OSX_ARCHITECTURES STREQUAL "arm64")
                set(AETHERKIRI_RFVP_RUST_TARGET "aarch64-apple-ios-sim")
            elseif(CMAKE_OSX_ARCHITECTURES STREQUAL "x86_64")
                set(AETHERKIRI_RFVP_RUST_TARGET "x86_64-apple-ios")
            endif()
        elseif(CMAKE_OSX_ARCHITECTURES STREQUAL "arm64")
            set(AETHERKIRI_RFVP_RUST_TARGET "aarch64-apple-ios")
        endif()
    elseif(CMAKE_OSX_ARCHITECTURES STREQUAL "arm64")
        set(AETHERKIRI_RFVP_RUST_TARGET "aarch64-apple-darwin")
    elseif(CMAKE_OSX_ARCHITECTURES STREQUAL "x86_64")
        set(AETHERKIRI_RFVP_RUST_TARGET "x86_64-apple-darwin")
    endif()
endif()
include(cmake/PrepareRfvpSources.cmake)
set(rfvp_prepared "${CMAKE_CURRENT_BINARY_DIR}/prepared")
aetherkiri_prepare_rfvp("${AETHERKIRI_RFVP_PROJECT_ROOT}" "${AETHERKIRI_RFVP_DIR}" "${rfvp_prepared}")
set(rfvp_features "soft-render-core,audio,native-video,random,image-formats,zlib-flate2")
set(rfvp_profile debug)
set(rfvp_profile_args)
set(rfvp_env "RUSTC=${RFVP_RUSTC}")
if(IOS AND CMAKE_OSX_DEPLOYMENT_TARGET)
    list(APPEND rfvp_env "IPHONEOS_DEPLOYMENT_TARGET=${CMAKE_OSX_DEPLOYMENT_TARGET}")
endif()
if(NOT CMAKE_BUILD_TYPE STREQUAL "Debug")
    set(rfvp_profile release)
    set(rfvp_profile_args --release)
endif()
if(AETHERKIRI_RFVP_RUST_TARGET MATCHES "-msvc$")
    set(rfvp_library "${rfvp_prepared}/target/${AETHERKIRI_RFVP_RUST_TARGET}/${rfvp_profile}/rfvp.lib")
else()
    set(rfvp_library "${rfvp_prepared}/target/${AETHERKIRI_RFVP_RUST_TARGET}/${rfvp_profile}/librfvp.a")
endif()
file(GLOB_RECURSE rfvp_inputs CONFIGURE_DEPENDS
    "${CMAKE_CURRENT_SOURCE_DIR}/rust/*.rs"
    "${AETHERKIRI_RFVP_DIR}/crates/*/src/*.rs"
    "${AETHERKIRI_RFVP_DIR}/crates/rfvp/tests/*.rs"
    "${AETHERKIRI_RFVP_DIR}/crates/*/Cargo.toml")
list(APPEND rfvp_inputs "${CMAKE_CURRENT_SOURCE_DIR}/Cargo.lock"
    "${CMAKE_CURRENT_SOURCE_DIR}/cmake/PrepareRfvpSources.cmake"
    "${CMAKE_CURRENT_SOURCE_DIR}/cmake/unused-embedded-helpers.patch"
    "${CMAKE_CURRENT_SOURCE_DIR}/cmake/east-asian-encodings.patch"
    "${AETHERKIRI_RFVP_PROJECT_ROOT}/apps/godot_app/assets/fonts/aetherkiri-runtime-cjk.otf")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS ${rfvp_inputs})
set(rfvp_build_command "${CMAKE_COMMAND}" -E env ${rfvp_env}
    "${RFVP_CARGO}" build --locked --manifest-path "${rfvp_prepared}/Cargo.toml"
    -p rfvp --lib --no-default-features --features "${rfvp_features}"
    --target "${AETHERKIRI_RFVP_RUST_TARGET}" ${rfvp_profile_args})
set(rfvp_outputs "${rfvp_library}")
set(rfvp_notice_platform "")
if(WIN32 AND BUILD_FLUTTER_WINDOWS_HOST)
    set(rfvp_notice_platform windows)
elseif(LINUX AND AETHERKIRI_LINUX_SYSTEM_DEPENDENCIES AND BUILD_NATIVE_HOST AND
       BUILD_NATIVE_HOST_SHARED AND NOT BUILD_GODOT_EXTENSION)
    set(rfvp_notice_platform linux)
endif()
if(rfvp_notice_platform)
    set(rfvp_notices "${CMAKE_BINARY_DIR}/flutter-${rfvp_notice_platform}-provider-licenses/rfvp")
    set(rfvp_supplements "${CMAKE_CURRENT_SOURCE_DIR}/licenses")
    set(rfvp_notice_script "${CMAKE_CURRENT_SOURCE_DIR}/cmake/StageRustNotices.cmake")
    file(GLOB_RECURSE rfvp_supplement_files CONFIGURE_DEPENDS "${rfvp_supplements}/*")
    configure_file("${AETHERKIRI_RFVP_DIR}/LICENSE" "${rfvp_notices}/rfvp-MPL-2.0.txt" COPYONLY)
    configure_file("${rfvp_supplements}/README.md" "${rfvp_notices}/NOTICE-SOURCES.md" COPYONLY)
    list(APPEND rfvp_outputs "${rfvp_notices}/cargo-packages.txt")
    list(APPEND rfvp_inputs "${rfvp_notice_script}" ${rfvp_supplement_files}
        "${AETHERKIRI_RFVP_DIR}/LICENSE" "${RFVP_RUSTC}" "${RFVP_CARGO}")
    # Pass the Cargo command list as one argument to the capture script.
    string(REPLACE ";" "\\;" rfvp_capture_command "${rfvp_build_command}")
    set(rfvp_build_command "${CMAKE_COMMAND}"
        "-DRFVP_CARGO_BUILD=${rfvp_capture_command}"
        "-DRFVP_ARTIFACTS=${CMAKE_CURRENT_BINARY_DIR}/cargo-artifacts.jsonl"
        "-DRFVP_WORKSPACE=${rfvp_prepared}"
        "-DRFVP_LIBRARY=${rfvp_library}"
        "-DRFVP_TARGET=${AETHERKIRI_RFVP_RUST_TARGET}"
        "-DRFVP_RUSTC=${RFVP_RUSTC}"
        "-DRFVP_NOTICES=${rfvp_notices}"
        "-DRFVP_SUPPLEMENTS=${rfvp_supplements}"
        -P "${rfvp_notice_script}")
endif()
add_custom_command(OUTPUT ${rfvp_outputs}
    COMMAND ${rfvp_build_command}
    DEPENDS ${rfvp_inputs}
    WORKING_DIRECTORY "${rfvp_prepared}" VERBATIM USES_TERMINAL)
add_custom_target(aether_rfvp_rust_build DEPENDS ${rfvp_outputs})
add_library(aether_rfvp_rust STATIC IMPORTED GLOBAL)
set_target_properties(aether_rfvp_rust PROPERTIES IMPORTED_LOCATION "${rfvp_library}")
add_dependencies(aether_rfvp_rust aether_rfvp_rust_build)
add_library(aether_rfvp_runtime STATIC src/rfvp_runtime_provider.cpp)
target_compile_features(aether_rfvp_runtime PUBLIC cxx_std_17)
set_target_properties(aether_rfvp_runtime PROPERTIES POSITION_INDEPENDENT_CODE ON)
target_include_directories(aether_rfvp_runtime PUBLIC include
    "${AETHERKIRI_RFVP_PROJECT_ROOT}/abi/include")
if(NOT TARGET aether_game_text_settings)
    add_subdirectory("${AETHERKIRI_RFVP_PROJECT_ROOT}/bridge/game_hooks/text_settings" "game_text_settings")
endif()
target_link_libraries(aether_rfvp_runtime PUBLIC aether_rfvp_rust PRIVATE aether_game_text_settings)
if(APPLE)
    target_link_libraries(aether_rfvp_runtime PUBLIC
        "-framework AudioToolbox" "-framework CoreAudio" "-framework CoreFoundation"
        "-framework Foundation" "-framework Security" "-framework SystemConfiguration")
elseif(WIN32)
    # Rust's platform libraries plus the pinned WASAPI backend's property and WinRT helpers.
    target_link_libraries(aether_rfvp_runtime PUBLIC
        ws2_32 userenv bcrypt ntdll advapi32 dbghelp ole32 avrt propsys runtimeobject)
else()
    target_link_libraries(aether_rfvp_runtime PUBLIC pthread dl m asound)
endif()
if(PROJECT_IS_TOP_LEVEL OR ENABLE_TESTS)
    enable_testing()
    add_executable(rfvp-decoder-link-test tests/decoder_link.cpp)
    target_link_libraries(rfvp-decoder-link-test PRIVATE aether_rfvp_runtime)
    add_test(NAME rfvp-decoder-link COMMAND rfvp-decoder-link-test)
    add_executable(rfvp-provider-test tests/provider.cpp)
    target_link_libraries(rfvp-provider-test PRIVATE aether_rfvp_runtime)
    target_compile_definitions(rfvp-provider-test PRIVATE
        RFVP_TEST_DEMO="${AETHERKIRI_RFVP_DIR}/win95_painter_demo")
    add_test(NAME rfvp-provider COMMAND rfvp-provider-test)
    set_tests_properties(rfvp-provider PROPERTIES TIMEOUT 60)
    add_test(NAME rfvp-host-regressions
        COMMAND "${CMAKE_COMMAND}" -E env "RUSTC=${RFVP_RUSTC}"
            "${RFVP_CARGO}" test --locked --manifest-path "${rfvp_prepared}/Cargo.toml"
            -p rfvp --lib --no-default-features --features "${rfvp_features}"
            --target "${AETHERKIRI_RFVP_RUST_TARGET}" ${rfvp_profile_args}
            host_ -- --test-threads=1)
    set_tests_properties(rfvp-host-regressions PROPERTIES TIMEOUT 180)
    # Exercise the upstream regressions in the same prepared host workspace.
    add_test(NAME rfvp-vm-text-regressions
        COMMAND "${CMAKE_COMMAND}" -E env "RUSTC=${RFVP_RUSTC}"
            "${RFVP_CARGO}" test --locked --manifest-path "${rfvp_prepared}/Cargo.toml"
            -p rfvp --lib --no-default-features --features "${rfvp_features}"
            --target "${AETHERKIRI_RFVP_RUST_TARGET}" ${rfvp_profile_args}
            vm_runner::tests:: -- --test-threads=1)
    add_test(NAME rfvp-graph-snapshot-regressions
        COMMAND "${CMAKE_COMMAND}" -E env "RUSTC=${RFVP_RUSTC}"
            "${RFVP_CARGO}" test --locked --manifest-path "${rfvp_prepared}/Cargo.toml"
            -p rfvp --test graph_snapshot --no-default-features --features "${rfvp_features}"
            --target "${AETHERKIRI_RFVP_RUST_TARGET}" ${rfvp_profile_args}
            -- --test-threads=1)
    add_test(NAME rfvp-timer-regressions
        COMMAND "${CMAKE_COMMAND}" -E env "RUSTC=${RFVP_RUSTC}"
            "${RFVP_CARGO}" test --locked --manifest-path "${rfvp_prepared}/Cargo.toml"
            -p rfvp --lib --no-default-features --features "${rfvp_features}"
            --target "${AETHERKIRI_RFVP_RUST_TARGET}" ${rfvp_profile_args}
            subsystem::resources::timer_manager::tests:: -- --test-threads=1)
    set_tests_properties(rfvp-vm-text-regressions rfvp-graph-snapshot-regressions
        rfvp-timer-regressions PROPERTIES TIMEOUT 180)
endif()
