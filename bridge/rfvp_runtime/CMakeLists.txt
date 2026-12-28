cmake_minimum_required(VERSION 3.28)
project(aether_rfvp_runtime LANGUAGES CXX)

get_filename_component(AETHERKIRI_RFVP_PROJECT_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../.." ABSOLUTE)
if(NOT AETHERKIRI_RFVP_DIR)
    set(AETHERKIRI_RFVP_DIR "${AETHERKIRI_RFVP_PROJECT_ROOT}/packages/rfvp")
endif()
if(NOT EXISTS "${AETHERKIRI_RFVP_DIR}/crates/rfvp/Cargo.toml")
    message(FATAL_ERROR "Initialize packages/rfvp with git submodule update --init packages/rfvp")
endif()
if(EMSCRIPTEN OR WEB)
    message(FATAL_ERROR "The embedded rfvp provider requires a native target")
endif()
find_program(RFVP_CARGO cargo REQUIRED)
find_program(RFVP_RUSTC rustc REQUIRED)
set(rfvp_env "RUSTC=${RFVP_RUSTC}")
if(ANDROID)
    if(NOT CMAKE_ANDROID_ARCH_ABI STREQUAL "arm64-v8a")
        message(FATAL_ERROR "The RFVP Android host requires arm64-v8a")
    endif()
    set(AETHERKIRI_RFVP_RUST_TARGET "aarch64-linux-android")
    # Oboe builds C++ from Cargo. Use the same NDK and API as the extension.
    get_filename_component(ndk_bin "${CMAKE_CXX_COMPILER}" DIRECTORY)
    set(rfvp_android_api "${ANDROID_PLATFORM_LEVEL}")
    if(NOT rfvp_android_api)
        set(rfvp_android_api "${CMAKE_SYSTEM_VERSION}")
    endif()
    set(ndk_clang "${ndk_bin}/${AETHERKIRI_RFVP_RUST_TARGET}${rfvp_android_api}-clang")
    set(ndk_clangxx "${ndk_clang}++")
    if(CMAKE_HOST_WIN32)
        string(APPEND ndk_clang ".cmd")
        string(APPEND ndk_clangxx ".cmd")
    endif()
    if(NOT EXISTS "${ndk_clang}" OR NOT EXISTS "${ndk_clangxx}")
        message(FATAL_ERROR "Missing Android NDK compiler wrappers for RFVP: ${ndk_clang}")
    endif()
    list(APPEND rfvp_env
        "CC_aarch64_linux_android=${ndk_clang}"
        "CXX_aarch64_linux_android=${ndk_clangxx}"
        "AR_aarch64_linux_android=${CMAKE_AR}"
        "CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER=${ndk_clang}")
else()
    execute_process(COMMAND "${RFVP_RUSTC}" -vV OUTPUT_VARIABLE rust_version COMMAND_ERROR_IS_FATAL ANY)
    string(REGEX MATCH "host: ([^\n]+)" unused "${rust_version}")
    set(AETHERKIRI_RFVP_RUST_TARGET "${CMAKE_MATCH_1}" CACHE STRING "Rust target triple for rfvp")
endif()
if(APPLE AND CMAKE_OSX_ARCHITECTURES)
    list(LENGTH CMAKE_OSX_ARCHITECTURES arch_count)
    if(NOT arch_count EQUAL 1)
        message(FATAL_ERROR "Build rfvp once per architecture before combining universal libraries")
    endif()
    if(IOS)
        if(CMAKE_OSX_SYSROOT STREQUAL "iphonesimulator")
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
if(NOT CMAKE_BUILD_TYPE STREQUAL "Debug")
    set(rfvp_profile release)
    set(rfvp_profile_args --release)
endif()
if(WIN32)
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
add_custom_command(OUTPUT "${rfvp_library}"
    COMMAND "${CMAKE_COMMAND}" -E env ${rfvp_env}
        "${RFVP_CARGO}" build --locked --manifest-path "${rfvp_prepared}/Cargo.toml"
        -p rfvp --lib --no-default-features --features "${rfvp_features}"
        --target "${AETHERKIRI_RFVP_RUST_TARGET}" ${rfvp_profile_args}
    DEPENDS ${rfvp_inputs}
    WORKING_DIRECTORY "${rfvp_prepared}" VERBATIM USES_TERMINAL)
add_custom_target(aether_rfvp_rust_build DEPENDS "${rfvp_library}")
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
target_link_libraries(aether_rfvp_runtime PRIVATE aether_game_text_settings)
if(ANDROID)
    # CPAL's oboe-sys bundles its own Oboe. Linking it into the extension
    # lets the host's incompatible AudioStreamBuilder win symbol resolution.
    # Keep the Rust archive and its C++ dependencies behind the RFVP C ABI.
    set(rfvp_exports "${CMAKE_CURRENT_SOURCE_DIR}/cmake/android.exports.map")
    add_library(aether_rfvp_android SHARED "${rfvp_exports}")
    set_target_properties(aether_rfvp_android PROPERTIES
        LINKER_LANGUAGE CXX LINK_DEPENDS "${rfvp_exports}")
    target_link_options(aether_rfvp_android PRIVATE
        "LINKER:--version-script=${rfvp_exports}" "LINKER:--gc-sections")
    target_link_libraries(aether_rfvp_android PRIVATE
        "$<LINK_LIBRARY:WHOLE_ARCHIVE,aether_rfvp_rust>" android log OpenSLES ${CMAKE_DL_LIBS} m)
    target_compile_definitions(aether_rfvp_runtime PRIVATE
        RFVP_ANDROID_SONAME="$<TARGET_SONAME_FILE_NAME:aether_rfvp_android>")
    target_link_libraries(aether_rfvp_runtime PUBLIC aether_rfvp_android PRIVATE ${CMAKE_DL_LIBS})
else()
    target_link_libraries(aether_rfvp_runtime PUBLIC aether_rfvp_rust)
endif()
if(APPLE)
    target_link_libraries(aether_rfvp_runtime PUBLIC
        "-framework AudioToolbox" "-framework CoreAudio" "-framework CoreFoundation"
        "-framework Foundation" "-framework Security" "-framework SystemConfiguration")
elseif(WIN32)
    target_link_libraries(aether_rfvp_runtime PUBLIC ws2_32 userenv bcrypt ntdll ole32 avrt)
elseif(NOT ANDROID)
    target_link_libraries(aether_rfvp_runtime PUBLIC pthread dl m asound)
endif()
if(PROJECT_IS_TOP_LEVEL OR ENABLE_TESTS)
    enable_testing()
    add_executable(rfvp-decoder-link-test tests/decoder_link.cpp)
    target_link_libraries(rfvp-decoder-link-test PRIVATE aether_rfvp_runtime)
    add_test(NAME rfvp-decoder-link COMMAND rfvp-decoder-link-test)
    if(ANDROID)
        # These checks run on the build host using the Android NDK tools.
        add_test(NAME rfvp-android-elf-exports
            COMMAND "${CMAKE_NM}" -D --defined-only -C "$<TARGET_FILE:aether_rfvp_android>")
        set_tests_properties(rfvp-android-elf-exports PROPERTIES
            PASS_REGULAR_EXPRESSION "aether_rfvp_initialize_android"
            FAIL_REGULAR_EXPRESSION "oboe::|SL_IID_")
        # A shell test has no Java VM. Exercise the guard here and run the
        # actual game lifecycle in the Android app.
        add_executable(rfvp-android-context-test tests/android_context.cpp)
        target_link_libraries(rfvp-android-context-test PRIVATE aether_rfvp_runtime)
        add_test(NAME rfvp-android-context COMMAND rfvp-android-context-test)
        return()
    endif()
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
