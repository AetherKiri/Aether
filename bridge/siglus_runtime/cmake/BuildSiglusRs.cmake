# BuildSiglusRs.cmake — builds the packages/AetherSiglus workspace into a Rust
# static library consumable by the AetherKiri bridges.
#
# The public entry point is aetherkiri_add_siglus_rs(<imported-target>), which:
#   * locates a Rust toolchain (cargo/rustc),
#   * maps the active CMake platform to a Rust target triple,
#   * schedules an always-run `cargo rustc --crate-type staticlib` build of the
#     embedded VisualArts launcher (cargo itself stays incremental),
#   * creates a GLOBAL IMPORTED STATIC target pointing at the archive so plain
#     target_link_libraries() propagation carries it through intermediate
#     static libraries up to the final GDExtension shared object.
#
# The function sets <target>_FOUND in the parent scope on success. Callers on
# platforms that are not wired yet should treat a FALSE result as "skip the
# Siglus runtime", not as a configuration failure.

function(aetherkiri_deduce_rust_target out_triple)
    if(WEB OR EMSCRIPTEN)
        set(${out_triple} "wasm32-unknown-unknown" PARENT_SCOPE)
        return()
    endif()
    if(ANDROID)
        if(ANDROID_ABI MATCHES "arm64-v8a")
            set(${out_triple} "aarch64-linux-android" PARENT_SCOPE)
        elseif(ANDROID_ABI MATCHES "armeabi-v7a")
            set(${out_triple} "armv7-linux-androideabi" PARENT_SCOPE)
        elseif(ANDROID_ABI MATCHES "x86_64")
            set(${out_triple} "x86_64-linux-android" PARENT_SCOPE)
        elseif(ANDROID_ABI MATCHES "x86")
            set(${out_triple} "i686-linux-android" PARENT_SCOPE)
        else()
            set(${out_triple} "" PARENT_SCOPE)
        endif()
        return()
    endif()
    if(IOS)
        # CMake may resolve the SDK name to an absolute path such as
        # iPhoneSimulator.platform/Developer/SDKs/iPhoneSimulator.sdk.
        string(TOLOWER "${CMAKE_OSX_SYSROOT}" apple_sdk)
        if(apple_sdk MATCHES "iphonesimulator")
            if(CMAKE_OSX_ARCHITECTURES MATCHES "x86_64")
                set(${out_triple} "x86_64-apple-ios" PARENT_SCOPE)
            else()
                set(${out_triple} "aarch64-apple-ios-sim" PARENT_SCOPE)
            endif()
        else()
            set(${out_triple} "aarch64-apple-ios" PARENT_SCOPE)
        endif()
        return()
    endif()
    if(APPLE)
        if(CMAKE_OSX_ARCHITECTURES MATCHES "x86_64")
            set(${out_triple} "x86_64-apple-darwin" PARENT_SCOPE)
            return()
        elseif(CMAKE_OSX_ARCHITECTURES MATCHES "arm64")
            set(${out_triple} "aarch64-apple-darwin" PARENT_SCOPE)
            return()
        endif()
    endif()
    # Native desktop builds follow the toolchain's host triple.
    execute_process(
        COMMAND "${RUSTC_EXECUTABLE}" -vV
        OUTPUT_VARIABLE rustc_version_output
        ERROR_QUIET RESULT_VARIABLE rustc_result)
    if(NOT rustc_result EQUAL 0)
        set(${out_triple} "" PARENT_SCOPE)
        return()
    endif()
    string(REGEX MATCH "host: ([A-Za-z0-9_\\-]+)" _match "${rustc_version_output}")
    if(CMAKE_MATCH_1 STREQUAL "")
        set(${out_triple} "" PARENT_SCOPE)
    else()
        set(${out_triple} "${CMAKE_MATCH_1}" PARENT_SCOPE)
    endif()
endfunction()

function(aetherkiri_add_siglus_rs imported_target)
    find_program(CARGO_EXECUTABLE cargo)
    find_program(RUSTC_EXECUTABLE rustc)
    if(NOT CARGO_EXECUTABLE OR NOT RUSTC_EXECUTABLE)
        message(STATUS
            "Siglus runtime disabled: Rust toolchain (cargo/rustc) not found. "
            "Install https://rustup.rs to enable it.")
        set(${imported_target}_FOUND FALSE PARENT_SCOPE)
        return()
    endif()

    # A non-rustup toolchain (e.g. Homebrew's rust) can shadow the rustup
    # proxies on PATH while missing cross targets. Prefer the binary directory
    # of whichever toolchain `rustup` resolves to so installed std libraries
    # for android/ios/wasm targets are actually visible to the build.
    set(SIGLUS_TOOLCHAIN_BIN_DIR "")
    find_program(RUSTUP_EXECUTABLE rustup)
    if(RUSTUP_EXECUTABLE)
        execute_process(
            COMMAND "${RUSTUP_EXECUTABLE}" which rustc
            OUTPUT_VARIABLE resolved_rustc
            ERROR_QUIET RESULT_VARIABLE rustup_which_result)
        string(STRIP "${resolved_rustc}" resolved_rustc)
        if(rustup_which_result EQUAL 0 AND EXISTS "${resolved_rustc}")
            get_filename_component(SIGLUS_TOOLCHAIN_BIN_DIR "${resolved_rustc}" DIRECTORY)
            # Prefer the rustup-resolved binaries over whatever shadows them
            # on PATH (e.g. a non-rustup Homebrew rust without cross std).
            if(EXISTS "${SIGLUS_TOOLCHAIN_BIN_DIR}/cargo")
                set(CARGO_EXECUTABLE "${SIGLUS_TOOLCHAIN_BIN_DIR}/cargo")
            endif()
            if(EXISTS "${SIGLUS_TOOLCHAIN_BIN_DIR}/rustc")
                set(RUSTC_EXECUTABLE "${SIGLUS_TOOLCHAIN_BIN_DIR}/rustc")
            endif()
        endif()
    endif()

    aetherkiri_deduce_rust_target(rust_triple)
    if(rust_triple STREQUAL "")
        message(STATUS
            "Siglus runtime disabled: no Rust target mapping for this "
            "platform configuration yet.")
        set(${imported_target}_FOUND FALSE PARENT_SCOPE)
        return()
    endif()

    # The host build type and the Rust profile are normally kept in lockstep,
    # but keeping them independently selectable is useful for profiling: a
    # Debug Godot/editor shell can load an optimized Rust runtime without
    # changing the host's debug assertions or export mode. The environment
    # override is intentionally opt-in and is consumed at configure time, so
    # the generated cargo command remains deterministic afterwards.
    set(rust_profile_override "$ENV{AETHERKIRI_SIGLUS_RS_PROFILE}")
    if(DEFINED AETHERKIRI_SIGLUS_RS_PROFILE AND
            NOT "${AETHERKIRI_SIGLUS_RS_PROFILE}" STREQUAL "")
        set(rust_profile_override "${AETHERKIRI_SIGLUS_RS_PROFILE}")
    endif()
    string(TOLOWER "${rust_profile_override}" rust_profile_override)
    if(NOT "${rust_profile_override}" STREQUAL "" AND
            NOT "${rust_profile_override}" STREQUAL "debug" AND
            NOT "${rust_profile_override}" STREQUAL "release")
        message(FATAL_ERROR
            "AETHERKIRI_SIGLUS_RS_PROFILE must be debug or release, got "
            "${rust_profile_override}")
    endif()
    if("${rust_profile_override}" STREQUAL "release")
        set(rust_profile "release")
        set(rust_profile_flag "--release")
    elseif("${rust_profile_override}" STREQUAL "debug")
        set(rust_profile "debug")
        set(rust_profile_flag "")
    elseif(CMAKE_BUILD_TYPE STREQUAL "Debug")
        set(rust_profile "debug")
        set(rust_profile_flag "")
    else()
        set(rust_profile "release")
        set(rust_profile_flag "--release")
    endif()

    set(siglus_features "")
    if(SIGLUS_RUST_CRATE STREQUAL "game_launcher")
        set(siglus_features --no-default-features --features aether)
    endif()

    # The submodule stays pristine: sources are copied into the build tree,
    # the AetherKiri overlay (new files + git apply patches) is applied there,
    # and cargo builds from the workspace copy.
    set(SIGLUS_RS_WORKSPACE "${CMAKE_BINARY_DIR}/siglus-rs-workspace")
    set(SIGLUS_RS_MANIFEST
        "${SIGLUS_RS_WORKSPACE}/crates/${SIGLUS_RUST_CRATE}/Cargo.toml")

    set(SIGLUS_CARGO_TARGET_DIR "${CMAKE_BINARY_DIR}/siglus-rs-target")
    if(BUILD_FLUTTER_ANDROID_HOST AND AETHERKIRI_SIGLUS_ANDROID_CARGO_TARGET_DIR)
        set(SIGLUS_CARGO_TARGET_DIR "${AETHERKIRI_SIGLUS_ANDROID_CARGO_TARGET_DIR}")
    endif()
    # Rust names the staticlib `lib<crate>.a` on Unix/macOS but `<crate>.lib`
    # (no `lib` prefix) under the MSVC toolchain. Pick the right name so the
    # imported target resolves and the Godot extension can link it.
    if(WIN32 AND NOT MINGW)
        set(SIGLUS_STATIC_LIB
            "${SIGLUS_CARGO_TARGET_DIR}/${rust_triple}/${rust_profile}/${SIGLUS_RUST_CRATE}.lib")
    else()
        set(SIGLUS_STATIC_LIB
            "${SIGLUS_CARGO_TARGET_DIR}/${rust_triple}/${rust_profile}/lib${SIGLUS_RUST_CRATE}.a")
    endif()
    if(IOS AND BUILD_GODOT_EXTENSION)
        file(WRITE "${CMAKE_CURRENT_BINARY_DIR}/rust-archive-path" "${SIGLUS_STATIC_LIB}\n")
    endif()

    # Directories prepended to PATH for the cargo invocation. Kept as a single
    # combined PATH assignment because repeated PATH entries passed to
    # `cmake -E env` override each other instead of composing.
    set(siglus_path_leading "")

    if(ANDROID)
        # cc-rs-based native deps need the NDK clang wrappers. Static libs do
        # not link, but several dependency crates compile C code, which needs
        # an explicit cross compiler because the wrappers are not on PATH.
        set(siglus_ndk_home "$ENV{ANDROID_NDK_HOME}")
        if("${siglus_ndk_home}" STREQUAL "" AND DEFINED ANDROID_NDK)
            set(siglus_ndk_home "${ANDROID_NDK}")
        endif()
        if(NOT "${siglus_ndk_home}" STREQUAL "")
            if(CMAKE_HOST_APPLE)
                set(siglus_ndk_host_tag "darwin-x86_64")
            elseif(CMAKE_HOST_WIN32)
                set(siglus_ndk_host_tag "windows-x86_64")
            else()
                set(siglus_ndk_host_tag "linux-x86_64")
            endif()
            set(siglus_ndk_bin
                "${siglus_ndk_home}/toolchains/llvm/prebuilt/${siglus_ndk_host_tag}/bin")
            if(EXISTS "${siglus_ndk_bin}/clang")
                # Godot keeps the API 26 toolchain. The standalone Flutter
                # link discards the unused Android Activity entry points.
                set(siglus_ndk_api 26)
                if(BUILD_FLUTTER_ANDROID_HOST)
                    if(NOT "${ANDROID_PLATFORM}" MATCHES "^(android-)?([0-9]+)$")
                        message(FATAL_ERROR "Expected an Android API level, got ${ANDROID_PLATFORM}")
                    endif()
                    set(siglus_ndk_api "${CMAKE_MATCH_2}")
                    list(APPEND SIGLUS_PATH_PREFIX
                        "CARGO_INCREMENTAL=0"
                        "CARGO_PROFILE_DEV_DEBUG=0")
                endif()
                # Map the Rust triple to the NDK wrapper naming scheme.
                set(siglus_cc_name "")
                set(siglus_cxx_name "")
                if(rust_triple STREQUAL "aarch64-linux-android")
                    set(siglus_cc_name "aarch64-linux-android${siglus_ndk_api}-clang")
                    set(siglus_cxx_name "aarch64-linux-android${siglus_ndk_api}-clang++")
                elseif(rust_triple STREQUAL "armv7-linux-androideabi")
                    set(siglus_cc_name "armv7a-linux-androideabi${siglus_ndk_api}-clang")
                    set(siglus_cxx_name "armv7a-linux-androideabi${siglus_ndk_api}-clang++")
                elseif(rust_triple STREQUAL "i686-linux-android")
                    set(siglus_cc_name "i686-linux-android${siglus_ndk_api}-clang")
                    set(siglus_cxx_name "i686-linux-android${siglus_ndk_api}-clang++")
                elseif(rust_triple STREQUAL "x86_64-linux-android")
                    set(siglus_cc_name "x86_64-linux-android${siglus_ndk_api}-clang")
                    set(siglus_cxx_name "x86_64-linux-android${siglus_ndk_api}-clang++")
                endif()
                if(NOT "${siglus_cc_name}" STREQUAL "")
                    string(REPLACE "-" "_" siglus_triple_us "${rust_triple}")
                    string(TOUPPER "${siglus_triple_us}" siglus_cargo_target)
                    list(APPEND SIGLUS_PATH_PREFIX
                        "CC_${siglus_triple_us}=${siglus_ndk_bin}/${siglus_cc_name}"
                        "CXX_${siglus_triple_us}=${siglus_ndk_bin}/${siglus_cxx_name}"
                        "AR_${siglus_triple_us}=${siglus_ndk_bin}/llvm-ar"
                        # Cargo otherwise falls back to the host `cc` when a
                        # Rust dependency also emits a cdylib, which cannot
                        # resolve Android system libraries such as log/unwind.
                        "CARGO_TARGET_${siglus_cargo_target}_LINKER=${siglus_ndk_bin}/${siglus_cc_name}")
                endif()
            else()
                message(WARNING
                    "Siglus runtime: NDK toolchain bin not found under "
                    "\"${siglus_ndk_bin}\"; Rust native-dep builds may fail.")
                set(siglus_ndk_bin "")
            endif()
        else()
            message(WARNING
                "Siglus runtime: ANDROID build without ANDROID_NDK_HOME; "
                "Rust native-dep builds may fail.")
        endif()
    endif()

    if(CMAKE_HOST_UNIX)
        set(siglus_path_sep ":")
    else()
        set(siglus_path_sep ";")
    endif()
    if(NOT "${siglus_ndk_home}" STREQUAL "")
        string(APPEND siglus_path_leading "${siglus_ndk_bin}${siglus_path_sep}")
    endif()
    if(SIGLUS_TOOLCHAIN_BIN_DIR)
        string(APPEND siglus_path_leading "${SIGLUS_TOOLCHAIN_BIN_DIR}${siglus_path_sep}")
    endif()
    # The PATH assignment rides in a CMake list that is expanded *unquoted* into
    # `cmake -E env` arguments (see the add_custom_target below). On Windows the
    # PATH separator is ';', which is also CMake's list separator, so every ';'
    # in $ENV{PATH} would split the value into bogus env-var args and break the
    # cargo invocation ("no such file or directory"). Escape every ';' on
    # Windows so the value survives the unquoted expansion as a single arg.
    set(siglus_full_path "${siglus_path_leading}$ENV{PATH}")
    if(NOT CMAKE_HOST_UNIX)
        string(REPLACE ";" "\;" siglus_full_path "${siglus_full_path}")
    endif()
    list(PREPEND SIGLUS_PATH_PREFIX "PATH=${siglus_full_path}")

    # Rust and cc-rs native dependencies must use the embedding application's
    # deployment target instead of the active SDK's default.
    if(IOS AND CMAKE_OSX_DEPLOYMENT_TARGET AND rust_triple MATCHES "-apple-ios(-sim)?$")
        list(APPEND SIGLUS_PATH_PREFIX
            "IPHONEOS_DEPLOYMENT_TARGET=${CMAKE_OSX_DEPLOYMENT_TARGET}")
    elseif(APPLE AND NOT IOS AND CMAKE_OSX_DEPLOYMENT_TARGET
            AND rust_triple MATCHES "-apple-darwin$")
        list(APPEND SIGLUS_PATH_PREFIX
            "MACOSX_DEPLOYMENT_TARGET=${CMAKE_OSX_DEPLOYMENT_TARGET}")
    endif()

    # Panic = abort keeps unwinding from ever crossing the C boundary while the
    # runtime is still being wired behind the stub provider.
    set(SIGLUS_RUSTFLAGS "-C panic=abort")

    if(CMAKE_SYSTEM_NAME STREQUAL "Linux" OR (ANDROID AND BUILD_FLUTTER_ANDROID_HOST) OR
       (NOT BUILD_GODOT_EXTENSION AND AETHERKIRI_ENABLE_MINORI AND
        ((CMAKE_SYSTEM_NAME STREQUAL "Darwin" AND BUILD_FLUTTER_MACOS_HOST) OR
         (IOS AND BUILD_FLUTTER_IOS_HOST))))
        # These hosts can link Minori's independently built Rust staticlib.
        # Thin LTO folds std objects into Siglus archive members that the final
        # link must extract, duplicating Minori's std definitions. Keep these
        # members separate so the linker selects one copy of each symbol.
        list(APPEND SIGLUS_PATH_PREFIX "CARGO_PROFILE_RELEASE_LTO=off")
    endif()

    set(siglus_workspace_options "")
    if(BUILD_FLUTTER_ANDROID_HOST)
        list(APPEND siglus_workspace_options
            "-DSIGLUS_FALLBACK_FONT=${CMAKE_SOURCE_DIR}/apps/godot_app/assets/fonts/aetherkiri-runtime-cjk.otf")
    endif()
    add_custom_target(siglus_rs_prepare_workspace
        COMMAND ${CMAKE_COMMAND}
            -DSIGLUS_RS_SRC=${SIGLUS_RS_ROOT}
            -DSIGLUS_RS_WORKSPACE=${SIGLUS_RS_WORKSPACE}
            -DSIGLUS_OVERLAY_DIR=${CMAKE_CURRENT_SOURCE_DIR}/overlay
            ${siglus_workspace_options}
            -P ${CMAKE_CURRENT_SOURCE_DIR}/cmake/PrepareSiglusRsWorkspace.cmake
        VERBATIM)

    set(siglus_audio_check "")
    if(ANDROID)
        list(APPEND siglus_audio_check
            COMMAND "${CMAKE_COMMAND}" -E env "RUSTC=${RUSTC_EXECUTABLE}" "${CMAKE_COMMAND}"
                "-DCARGO_EXECUTABLE=${CARGO_EXECUTABLE}"
                "-DSIGLUS_RS_MANIFEST=${SIGLUS_RS_MANIFEST}"
                "-DSIGLUS_RUST_TARGET=${rust_triple}"
                "-DSIGLUS_RUST_CRATE=${SIGLUS_RUST_CRATE}"
                -P "${CMAKE_CURRENT_FUNCTION_LIST_DIR}/CheckSiglusAndroidAudio.cmake")
    endif()

    set(siglus_cargo_command "${CARGO_EXECUTABLE}" rustc)
    if(BUILD_FLUTTER_ANDROID_HOST)
        find_package(Python3 REQUIRED COMPONENTS Interpreter)
        set(siglus_notices "${CMAKE_CURRENT_BINARY_DIR}/android-rust-notices")
        set(siglus_cargo_command
            "${Python3_EXECUTABLE}" "${CMAKE_CURRENT_FUNCTION_LIST_DIR}/../build_android.py"
            "${RUSTC_EXECUTABLE}" "${rust_triple}" "${SIGLUS_RS_ROOT}" "${siglus_notices}"
            "${CARGO_EXECUTABLE}" rustc --locked --message-format=json-render-diagnostics)
    endif()
    add_custom_target(siglus_rs_cargo_build ALL
        COMMAND ${CMAKE_COMMAND} -E env
            ${SIGLUS_PATH_PREFIX}
            "CARGO_TARGET_DIR=${SIGLUS_CARGO_TARGET_DIR}"
            "RUSTFLAGS=${SIGLUS_RUSTFLAGS}"
            ${siglus_cargo_command}
                --manifest-path "${SIGLUS_RS_MANIFEST}"
                --target "${rust_triple}"
                ${siglus_features}
                --lib
                ${rust_profile_flag}
                --crate-type staticlib
        ${siglus_audio_check}
        BYPRODUCTS "${SIGLUS_STATIC_LIB}"
        USES_TERMINAL
        VERBATIM
        DEPENDS siglus_rs_prepare_workspace)

    add_library(${imported_target} STATIC IMPORTED GLOBAL)
    set_target_properties(${imported_target} PROPERTIES
        IMPORTED_LOCATION "${SIGLUS_STATIC_LIB}")
    if(BUILD_FLUTTER_ANDROID_HOST)
        set_property(TARGET ${imported_target} PROPERTY AETHER_SIGLUS_RUST_NOTICES "${siglus_notices}")
    endif()
    add_dependencies(${imported_target} siglus_rs_cargo_build)

    # wgpu/winit/kira pull system frameworks on Apple platforms. Linking them
    # here lets the dependency propagate to whichever target consumes the
    # archive, instead of teaching every consumer about Rust's link surface.
    if(APPLE)
        if(IOS)
            list(APPEND SIGLUS_APPLE_FRAMEWORKS
                UIKit Foundation CoreFoundation Metal QuartzCore Security
                CoreGraphics CoreAudio AudioToolbox)
        else()
            list(APPEND SIGLUS_APPLE_FRAMEWORKS
                AppKit Foundation ApplicationServices Carbon Metal QuartzCore IOKit Security
                CoreGraphics CoreAudio AudioToolbox AudioUnit)
        endif()
        set(siglus_framework_flags "")
        foreach(framework IN LISTS SIGLUS_APPLE_FRAMEWORKS)
            list(APPEND siglus_framework_flags
                "-framework ${framework}")
        endforeach()
        set_property(TARGET ${imported_target} APPEND PROPERTY
            INTERFACE_LINK_LIBRARIES "${siglus_framework_flags}")
    elseif(WIN32)
        # wgpu's GLES/WGL backend (wgpu_hal::gles::wgl) references wgl* entry
        # points from opengl32; winit's windows event loop uses Dwm* from
        # dwmapi and SetWindowTheme from uxtheme for dark-mode theming; and
        # wgpu's dx12 backend loads shaders via D3DCompile from d3dcompiler.
        # Cargo cannot propagate system link flags through a staticlib
        # consumer, so link them here to give every consumer the right
        # /DEFAULTLIB resolution.
        set_property(TARGET ${imported_target} APPEND PROPERTY
            INTERFACE_LINK_LIBRARIES
            ntdll user32 gdi32 shell32 ws2_32 bcrypt advapi32 ole32 oleaut32
            opengl32 dwmapi uxtheme d3dcompiler)
    elseif(UNIX AND NOT ANDROID)
        # Rodio's ALSA backend (siglus_rs movie/media audio) references
        # libasound directly from the static archive. Cargo cannot propagate
        # system link flags through a staticlib consumer, so link it here to
        # give every consumer a proper DT_NEEDED entry.
        find_library(SIGLUS_ALSA_LIBRARY NAMES asound REQUIRED)
        set_property(TARGET ${imported_target} APPEND PROPERTY
            INTERFACE_LINK_LIBRARIES "${SIGLUS_ALSA_LIBRARY}")
    endif()

    set(${imported_target}_FOUND TRUE PARENT_SCOPE)
endfunction()
