cmake_minimum_required(VERSION 3.28)

# Let CMake de-duplicate archives when the target linker can rescan them.
# Set policies before project() so vcpkg's add_library wrapper captures them,
# and keep the defaults in subprojects with an older CMake minimum.
foreach(_aetherkiri_link_policy CMP0156 CMP0179)
    if(POLICY ${_aetherkiri_link_policy})
        cmake_policy(SET ${_aetherkiri_link_policy} NEW)
        set(CMAKE_POLICY_DEFAULT_${_aetherkiri_link_policy} NEW)
    endif()
endforeach()
unset(_aetherkiri_link_policy)

# Use vcpkg's Boost package config when embedded subprojects call find_package.
# Set the policy before project() loads vcpkg's find_package wrapper.
if(POLICY CMP0167)
    cmake_policy(SET CMP0167 NEW)
endif()

find_program(CCACHE_PROGRAM ccache)

if (CCACHE_PROGRAM)
    set(CMAKE_C_COMPILER_LAUNCHER "${CCACHE_PROGRAM}")
    set(CMAKE_CXX_COMPILER_LAUNCHER "${CCACHE_PROGRAM}")
    message(STATUS "Ccache found: ${CCACHE_PROGRAM}")
endif ()

add_compile_definitions(
        $<$<CONFIG:Debug>:DEBUG>
        $<$<CONFIG:Debug>:_DEBUG>   # 对于 MSVC 兼容性
        $<$<NOT:$<CONFIG:Debug>>:NDEBUG>
)

# Detect Android build: Gradle may set CMAKE_SYSTEM_NAME=Android or VCPKG_TARGET_ANDROID=ON
# before project() is called; the ANDROID variable is only set after project().
if(VCPKG_TARGET_ANDROID OR CMAKE_SYSTEM_NAME STREQUAL "Android")
    set(VCPKG_TARGET_ANDROID ON)
    # Gradle passes ANDROID_NDK as a CMake -D variable, propagate it to env
    if(DEFINED ANDROID_NDK AND NOT DEFINED ENV{ANDROID_NDK_HOME})
        set(ENV{ANDROID_NDK_HOME} "${ANDROID_NDK}")
    elseif(DEFINED CMAKE_ANDROID_NDK AND NOT DEFINED ENV{ANDROID_NDK_HOME})
        set(ENV{ANDROID_NDK_HOME} "${CMAKE_ANDROID_NDK}")
    elseif(DEFINED ENV{ANDROID_NDK})
        set(ENV{ANDROID_NDK_HOME} "$ENV{ANDROID_NDK}")
    endif()
    # If Gradle already set CMAKE_TOOLCHAIN_FILE to vcpkg and VCPKG_CHAINLOAD_TOOLCHAIN_FILE
    # to the Android NDK toolchain, we only need to set VCPKG_TARGET_TRIPLET here.
    # Otherwise, fall back to the vcpkg_android.cmake helper.
    if(DEFINED VCPKG_CHAINLOAD_TOOLCHAIN_FILE)
        # Gradle already configured the toolchain chain; just set the triplet
        if(DEFINED VCPKG_ROOT AND NOT DEFINED ENV{VCPKG_ROOT})
            set(ENV{VCPKG_ROOT} "${VCPKG_ROOT}")
        endif()
        if(ANDROID_ABI MATCHES "arm64-v8a")
            set(VCPKG_TARGET_TRIPLET "arm64-android" CACHE STRING "" FORCE)
        elseif(ANDROID_ABI MATCHES "armeabi-v7a")
            set(VCPKG_TARGET_TRIPLET "arm-android" CACHE STRING "" FORCE)
        elseif(ANDROID_ABI MATCHES "x86_64")
            set(VCPKG_TARGET_TRIPLET "x64-android" CACHE STRING "" FORCE)
        elseif(ANDROID_ABI MATCHES "x86")
            set(VCPKG_TARGET_TRIPLET "x86-android" CACHE STRING "" FORCE)
        endif()
        message(STATUS "Android build with Gradle-managed toolchain: triplet=${VCPKG_TARGET_TRIPLET}")
    else()
        include(cmake/vcpkg_android.cmake)
    endif()
elseif(NOT DEFINED CMAKE_TOOLCHAIN_FILE AND "$ENV{CMAKE_TOOLCHAIN_FILE}" STREQUAL "")
    if(NOT "$ENV{VCPKG_ROOT}" STREQUAL "")
        set(CMAKE_TOOLCHAIN_FILE "$ENV{VCPKG_ROOT}/scripts/buildsystems/vcpkg.cmake")
    elseif(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/.devtools/vcpkg/scripts/buildsystems/vcpkg.cmake")
        set(CMAKE_TOOLCHAIN_FILE "${CMAKE_CURRENT_SOURCE_DIR}/.devtools/vcpkg/scripts/buildsystems/vcpkg.cmake")
    endif()
endif()

if(LINUX)
    include(cmake/MigrateLinuxVcpkgCache.cmake)
    aetherkiri_migrate_linux_vcpkg_cache()
endif()

project(AetherKiri)

# Apple runtime libraries and test targets use Objective-C++ across directories.
if(APPLE)
    enable_language(OBJCXX)
endif()

if(APPLE AND NOT IOS)
    # Imported targets and pkg-config paths can name the same archive, which
    # CMake cannot merge. Apple ld ignores those duplicate inputs safely.
    include(CheckLinkerFlag)
    check_linker_flag(CXX "LINKER:-no_warn_duplicate_libraries"
        AETHERKIRI_LINKER_HAS_NO_WARN_DUPLICATE_LIBRARIES)
    if(AETHERKIRI_LINKER_HAS_NO_WARN_DUPLICATE_LIBRARIES)
        add_link_options("LINKER:-no_warn_duplicate_libraries")
    endif()
endif()

# vcpkg's OpenAL target carries raw "-Wl,-framework,..." items in its
# interface. Imported targets are directory-scoped: every scope that calls
# find_package(OpenAL) gets a fresh copy with the raw flags, and the mixed
# C++/Swift Godot extension is linked by swiftc, which rejects the -Wl
# spelling. Each scope that creates an OpenAL::OpenAL copy must sanitize it
# to the driver-neutral LINKER: form (see aetherkiri_sanitize_openal_link).
function(aetherkiri_sanitize_openal_link)
    if(NOT TARGET OpenAL::OpenAL)
        return()
    endif()
    get_target_property(_aetherkiri_openal_interface OpenAL::OpenAL
        INTERFACE_LINK_LIBRARIES)
    if(NOT _aetherkiri_openal_interface)
        return()
    endif()
    list(FIND _aetherkiri_openal_interface "-Wl,-framework,AudioToolbox"
        _aetherkiri_openal_raw_index)
    if(_aetherkiri_openal_raw_index EQUAL -1)
        return()
    endif()
    set(_aetherkiri_openal_libraries)
    foreach(_item IN LISTS _aetherkiri_openal_interface)
        if(_item MATCHES "^-Wl,-framework,(.+)$")
            # CMake 3.28 parses LINKER: only in link options. Keep each
            # framework paired with its flag for both C++ and Swift drivers.
            target_link_options(OpenAL::OpenAL INTERFACE
                "LINKER:SHELL:-framework ${CMAKE_MATCH_1}")
        elseif(NOT _item STREQUAL "$<LINK_ONLY:-pthread>")
            list(APPEND _aetherkiri_openal_libraries "${_item}")
        endif()
    endforeach()
    set_target_properties(OpenAL::OpenAL PROPERTIES
        INTERFACE_LINK_LIBRARIES "${_aetherkiri_openal_libraries}")
endfunction()

if(ANDROID)
    add_compile_options(-Wno-inconsistent-missing-override)
endif()

if(WEB OR EMSCRIPTEN)
    # The Web triplet supplies GNU libiconv for writable game text encodings.
    # FindIconv's libc probe checks symbols without testing those encodings.
    set(Iconv_IS_BUILT_IN FALSE)
    add_compile_options(
        -fPIC
        -pthread
        -msimd128
        -sSUPPORT_LONGJMP=wasm
        -sWASM_LEGACY_EXCEPTIONS=1
        $<$<COMPILE_LANGUAGE:CXX>:-fwasm-exceptions>
    )
    add_link_options(
        -pthread
        -msimd128
        -sSUPPORT_LONGJMP=wasm
        -sWASM_LEGACY_EXCEPTIONS=1
        -fwasm-exceptions
    )
endif()

option(BUILD_ENGINE_API "build engine_api bridge shared library" ON)
option(BUILD_GODOT_EXTENSION "build Godot GDExtension host library" ON)
set(_aetherkiri_eliq_default_dir "${CMAKE_CURRENT_SOURCE_DIR}/packages/AetherELIQ")
if(NOT "$ENV{AETHERKIRI_ELIQ_DIR}" STREQUAL "")
    set(_aetherkiri_eliq_default_dir "$ENV{AETHERKIRI_ELIQ_DIR}")
endif()
set(AETHERKIRI_ELIQ_DIR "${_aetherkiri_eliq_default_dir}"
    CACHE PATH "path to an AetherELIQ runtime checkout")
unset(_aetherkiri_eliq_default_dir)

# vcpkg SDL2::SDL2-static marks GameController, Metal, and QuartzCore as
# WEAK_FRAMEWORK while SDL3::SDL3-static (AetherLuca) marks them as FRAMEWORK.
# CMake forbids linking both forms into the same Apple target, so promote and
# normalize SDL2::SDL2-static before any subdirectory calls find_package(SDL2).
if(AETHERKIRI_ENABLE_LUCA AND APPLE AND NOT (WEB OR EMSCRIPTEN))
    find_package(SDL2 CONFIG QUIET)
    if(TARGET SDL2::SDL2-static)
        set_target_properties(SDL2::SDL2-static PROPERTIES IMPORTED_GLOBAL TRUE)
        get_target_property(_aether_sdl2_libs SDL2::SDL2-static INTERFACE_LINK_LIBRARIES)
        if(_aether_sdl2_libs)
            foreach(_aether_fw GameController Metal QuartzCore)
                string(REPLACE
                    "$<LINK_LIBRARY:WEAK_FRAMEWORK,${_aether_fw}>"
                    "$<LINK_LIBRARY:FRAMEWORK,${_aether_fw}>"
                    _aether_sdl2_libs "${_aether_sdl2_libs}")
            endforeach()
            set_property(TARGET SDL2::SDL2-static PROPERTY
                INTERFACE_LINK_LIBRARIES "${_aether_sdl2_libs}")
        endif()
    endif()
endif()
set(AETHERKIRI_ARTEMIS_DIR "${CMAKE_CURRENT_SOURCE_DIR}/packages/AetherArtemis"
    CACHE PATH "path to an AetherArtemis runtime checkout")
include(cmake/AetherKiriRuntimes.cmake)
if(AETHERKIRI_ENABLE_ARTEMIS_RUNTIME OR AETHERARTEMIS_BUILD_TESTS)
    if(NOT EXISTS "${AETHERKIRI_ARTEMIS_DIR}/CMakeLists.txt")
        message(FATAL_ERROR
            "Artemis requires packages/AetherArtemis. Initialize the submodule, "
            "set AETHERKIRI_ARTEMIS_DIR or disable AETHERKIRI_ENABLE_ARTEMIS_RUNTIME "
            "and AETHERARTEMIS_BUILD_TESTS.")
    endif()
    if(NOT DEFINED AETHERARTEMIS_BUILD_TESTS)
        set(AETHERARTEMIS_BUILD_TESTS OFF)
    endif()
    add_subdirectory("${AETHERKIRI_ARTEMIS_DIR}"
        "${CMAKE_BINARY_DIR}/packages/AetherArtemis")
endif()
if(AETHERKIRI_ENABLE_ARTEMIS_RUNTIME)
    add_compile_definitions(AETHERKIRI_ENABLE_ARTEMIS_RUNTIME)
endif()

option(ENABLE_TESTS "enable tests execute build(exclude android)" ON)
set(AETHERKIRI_BUILD_NATIVE_RUNTIME_TESTS OFF)
if(ENABLE_TESTS AND NOT (IOS OR ANDROID OR WEB OR EMSCRIPTEN))
    set(AETHERKIRI_BUILD_NATIVE_RUNTIME_TESTS ON)
    # Enable CTest before provider subdirectories register their tests.
    enable_testing()
endif()
option(BUILD_TOOLS "build tools execute build(exclude android ios)" ON)
option(BUILD_NATIVE_HOST "build the standalone native runtime host library" OFF)
option(AETHERKIRI_BUILD_KRKR_AGENT_HOST "build the standalone KiriKiri Agent host" OFF)
if(AETHERKIRI_BUILD_KRKR_AGENT_HOST)
    if(NOT BUILD_ENGINE_API)
        message(FATAL_ERROR "The KiriKiri Agent host requires BUILD_ENGINE_API=ON")
    endif()
    if(IOS OR ANDROID OR WEB OR EMSCRIPTEN)
        message(FATAL_ERROR "The KiriKiri Agent host is a desktop development tool")
    endif()
    # The opt-in tool necessarily needs KiriKiri, including selective builds
    # that turn the normal runtime defaults off.
    set(AETHERKIRI_ENABLE_KRKR2 ON)
    set(BUILD_NATIVE_HOST ON)
    set(BUILD_TOOLS ON)
endif()
option(AETHERKIRI_BUILD_QLIE_TESTS "Build the extracted QLIE test suites" OFF)
if(AETHERKIRI_BUILD_QLIE_TESTS AND (NOT ENABLE_TESTS OR IOS OR ANDROID OR WEB OR EMSCRIPTEN))
    message(FATAL_ERROR "QLIE test suites require ENABLE_TESTS and a desktop build")
endif()
if(AETHERKIRI_ENABLE_QLIE OR AETHERKIRI_BUILD_QLIE_TESTS)
    set(_aetherkiri_eliq_config "${AETHERKIRI_ELIQ_DIR}/cmake/AetherELIQConfig.cmake")
    if(NOT EXISTS "${_aetherkiri_eliq_config}")
        message(FATAL_ERROR "QLIE is enabled but the AetherELIQ provider is unavailable. Initialize packages/AetherELIQ or set AETHERKIRI_ELIQ_DIR.")
    endif()
    unset(AETHERELIQ_QLIE_HOST_API_VERSION)
    include("${_aetherkiri_eliq_config}")
    unset(_aetherkiri_eliq_config)
    if(NOT "${AETHERELIQ_QLIE_HOST_API_VERSION}" STREQUAL "1" OR
       NOT COMMAND aethereliq_extend_qlie)
        message(FATAL_ERROR "AetherELIQ QLIE host API is incompatible; this checkout requires version 1")
    endif()
endif()
if(AETHERKIRI_ENABLE_QLIE)
    message(STATUS "AetherELIQ runtime provider: enabled")
endif()
if(AETHERKIRI_BUILD_QLIE_TESTS AND NOT COMMAND aethereliq_add_tests)
    message(FATAL_ERROR "The AetherELIQ package does not provide aethereliq_add_tests")
endif()
option(BUILD_GPU_BRIDGE "build legacy external GPU bridge renderer" OFF)
option(AETHERKIRI_ENABLE_CODE_OBFUSCATION
       "obfuscate private Internal translation units in release builds" OFF)
set(AETHERKIRI_OBFUSCATOR_PLUGIN "" CACHE FILEPATH
    "path to a Kagura LLVM pass plugin built for the active Clang")
set(AETHERKIRI_OBFUSCATION_BUILD_ID "local" CACHE STRING
    "non-secret identifier mixed into deterministic obfuscation output")
option(AETHERKIRI_ENABLE_INTERNAL
       "enable optional private AetherInternal packages when available" ON)
set(AETHERKIRI_EXHIBIT_DIR "${CMAKE_CURRENT_SOURCE_DIR}/packages/AetherExHIBIT"
    CACHE PATH "Path to the AetherExHIBIT package")
set(AETHERKIRI_SOFTPAL_DIR
    "${CMAKE_CURRENT_SOURCE_DIR}/packages/AetherSoftPal"
    CACHE PATH "path to an AetherSoftPal package checkout")
set(AETHERKIRI_MOTIONPLAYER_BACKEND_API_VERSION 4)
set(AETHERKIRI_LIVE2D_HOST_API_VERSION 1)
set(AETHERKIRI_FRAME_EFFECT_HOST_API_VERSION 3)
set(AETHERKIRI_INTERNAL_DIR
    "${CMAKE_CURRENT_SOURCE_DIR}/packages/AetherInternal"
    CACHE PATH "path to an AetherInternal package checkout")
set(AETHERKIRI_LEAFTTT_DIR
    "${CMAKE_CURRENT_SOURCE_DIR}/packages/AetherLeafTtt"
    CACHE PATH "path to an AetherLeafTtt runtime checkout")
# Local checkouts for the runtime submodules. Point these at a working copy
# to iterate on a runtime without committing a gitlink bump (same pattern as
# AETHERKIRI_INTERNAL_DIR).
set(AETHERKIRI_ONSCRIPTERYURI_DIR
    "${CMAKE_CURRENT_SOURCE_DIR}/packages/AetherONScripterYuri"
    CACHE PATH "path to an OnscripterYuri runtime checkout")
set(AETHERKIRI_SYSTEM3_DIR
    "${CMAKE_CURRENT_SOURCE_DIR}/packages/AetherSystem3"
    CACHE PATH "path to a system3 runtime checkout")
set(AETHERKIRI_XSYSTEM35_DIR
    "${CMAKE_CURRENT_SOURCE_DIR}/packages/AetherSystem35"
    CACHE PATH "path to an xsystem35 runtime checkout")
set(AETHERKIRI_XSYSTEM4_DIR
    "${CMAKE_CURRENT_SOURCE_DIR}/packages/AetherSystem4"
    CACHE PATH "path to an xsystem4 runtime checkout")
set(AETHERKIRI_SIGLUS_DIR
    "${CMAKE_CURRENT_SOURCE_DIR}/packages/AetherSiglus"
    CACHE PATH "path to a siglus_rs runtime checkout")
set(AETHERKIRI_MINORI_DIR
    "${CMAKE_CURRENT_SOURCE_DIR}/packages/AetherMinori"
    CACHE PATH "path to an AetherMinori runtime checkout")
set(AETHERKIRI_ENTISGLS_DIR
    "${CMAKE_CURRENT_SOURCE_DIR}/packages/AetherEntisGLS"
    CACHE PATH "path to the EntisGLS-SDL3 aether branch checkout")
set(AETHERKIRI_SHIINARIO_DIR
    "${CMAKE_CURRENT_SOURCE_DIR}/packages/AetherShiinaRio"
    CACHE PATH "path to an AetherShiinaRio (OpenShiina) runtime checkout")
set(AETHERKIRI_N2SYSTEM_DIR
    "${CMAKE_CURRENT_SOURCE_DIR}/packages/AetherN2System"
    CACHE PATH "path to an AetherN2System runtime checkout")
set(AETHERKIRI_RFVP_DIR
    "${CMAKE_CURRENT_SOURCE_DIR}/packages/rfvp"
    CACHE PATH "path to an rfvp runtime checkout")
set(AETHERKIRI_MAGES_DIR
    "${CMAKE_CURRENT_SOURCE_DIR}/packages/AetherMAGES"
    CACHE PATH "path to an AetherMAGES (impacto) runtime submodule checkout")

include(cmake/AetherKiriBinaryProtection.cmake)
# Unify the Rust toolchain resolution before any runtime subproject runs its
# own find_program(cargo) (see cmake/RustToolchain.cmake).
include(cmake/RustToolchain.cmake)

set(AETHERKIRI_INTERNAL_ENABLED OFF)
if(AETHERKIRI_ENABLE_INTERNAL)
    # Use a normal (non-cache) package hint so a previous configured checkout
    # cannot keep a removed/private submodule enabled through stale cache.
    set(AetherInternal_DIR "${AETHERKIRI_INTERNAL_DIR}/cmake")
    unset(AetherInternal_FOUND)
    find_package(AetherInternal CONFIG QUIET
        NO_DEFAULT_PATH)
    if(AetherInternal_FOUND)
        if(NOT AETHERINTERNAL_PACKAGE_API_VERSION EQUAL 9 OR
           NOT AETHERINTERNAL_REQUIRED_MOTIONPLAYER_API_VERSION EQUAL
               AETHERKIRI_MOTIONPLAYER_BACKEND_API_VERSION OR
           NOT AETHERINTERNAL_REQUIRED_LIVE2D_HOST_API_VERSION EQUAL
               AETHERKIRI_LIVE2D_HOST_API_VERSION OR
           NOT AETHERINTERNAL_REQUIRED_FRAME_EFFECT_HOST_API_VERSION EQUAL
               AETHERKIRI_FRAME_EFFECT_HOST_API_VERSION OR
           NOT COMMAND aetherinternal_add_runtime_providers OR
           NOT COMMAND aetherinternal_add_runtime_tests OR
           NOT COMMAND aetherinternal_extend_motionplayer OR
           NOT COMMAND aetherinternal_extend_psbfile OR
           NOT COMMAND aetherinternal_extend_legacy_plugins OR
           NOT COMMAND aetherinternal_extend_live2d OR
           NOT COMMAND aetherinternal_extend_catsystem2 OR
           NOT COMMAND aetherinternal_extend_catsystem2_tests OR
           NOT COMMAND aetherinternal_add_catsystem2_probe OR
           NOT COMMAND aetherinternal_extend_artemis OR
           NOT COMMAND aetherinternal_extend_text_translation OR
           NOT COMMAND aetherinternal_extend_godot_extension OR
           NOT COMMAND aetherinternal_extend_krkr2plugin OR
           NOT COMMAND aetherinternal_extend_krkr2plugin_tests)
            message(FATAL_ERROR
                "AetherInternal is present but is incompatible with the "
                "motionplayer backend contract required by this checkout")
        endif()
        set(AETHERKIRI_INTERNAL_ENABLED ON)
    endif()
endif()

if(AETHERKIRI_INTERNAL_ENABLED)
    # Other providers can consume the public bridge headers and Lua 5.1
    # without configuring the Artemis runtime or its KiriKiri host.
    if(NOT TARGET aether_emote_bridge AND
       EXISTS "${AETHERKIRI_ARTEMIS_DIR}/include/CMakeLists.txt")
        add_subdirectory("${AETHERKIRI_ARTEMIS_DIR}/include"
            "${CMAKE_BINARY_DIR}/packages/AetherArtemis/include")
    endif()
    if(AETHERKIRI_ENABLE_ADVHD AND NOT TARGET aetherartemis_lua AND
       EXISTS "${AETHERKIRI_ARTEMIS_DIR}/third_party/lua/CMakeLists.txt")
        add_subdirectory("${AETHERKIRI_ARTEMIS_DIR}/third_party/lua"
            "${CMAKE_BINARY_DIR}/packages/AetherArtemis/third_party/lua" EXCLUDE_FROM_ALL)
    endif()
    message(STATUS "AetherInternal E-mote/Live2D package: enabled")
else()
    message(STATUS "AetherInternal package: unavailable; using public fallbacks")
endif()

if(AETHERKIRI_ENABLE_WA2)
    set(AetherLeafTtt_DIR "${AETHERKIRI_LEAFTTT_DIR}/cmake")
    find_package(AetherLeafTtt CONFIG QUIET NO_DEFAULT_PATH)
    if(NOT AetherLeafTtt_FOUND OR
       NOT COMMAND aether_leafttt_add_wa2_sources)
        message(FATAL_ERROR
            "WA2 is enabled but the AetherLeafTtt provider package is unavailable")
    endif()
endif()

if(AETHERKIRI_ENABLE_NEXAS)
    set(AetherNeXAS_DIR "${AETHERKIRI_NEXAS_DIR}/cmake")
    if(NOT EXISTS "${AetherNeXAS_DIR}/AetherNeXASConfig.cmake")
        message(FATAL_ERROR "Initialize packages/AetherNeXAS or set AETHERKIRI_NEXAS_DIR")
    endif()
    find_package(AetherNeXAS CONFIG REQUIRED NO_DEFAULT_PATH)
    if(NOT AETHERNEXAS_PACKAGE_API_VERSION EQUAL 2 OR
       NOT COMMAND aethernexas_extend_godot_extension)
        message(FATAL_ERROR "AetherNeXAS package API is incompatible")
    endif()
endif()

if(AETHERKIRI_ENABLE_SOFTPAL_RUNTIME)
    set(AetherSoftPal_DIR "${AETHERKIRI_SOFTPAL_DIR}/cmake")
    find_package(AetherSoftPal CONFIG REQUIRED NO_DEFAULT_PATH)
    if(NOT AETHERSOFTPAL_PACKAGE_API_VERSION EQUAL 1 OR
       NOT COMMAND aethersoftpal_extend_engine_api)
        message(FATAL_ERROR "AetherSoftPal package API is incompatible")
    endif()
    message(STATUS "AetherSoftPal runtime provider: enabled")
else()
    message(STATUS "AetherSoftPal runtime provider: disabled")
endif()

set(CMAKE_C_STANDARD 17)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

# The krkr2 engine runtime lives in its own repository (issue #241 Phase 2,
# AetherKiri/AetherKrkr) and is embedded as the packages/AetherKrkr submodule. The engine uses the
# public ABI headers in its visual and utility modules.
set(AETHERKIRI_KRKR_DIR
    "${CMAKE_CURRENT_SOURCE_DIR}/packages/AetherKrkr"
    CACHE PATH "path to a krkr2 engine checkout")
set(KRKR2_ENGINE_ABI_INCLUDE_DIR
    "${CMAKE_CURRENT_SOURCE_DIR}/abi/include")

if(MSVC)
    add_compile_options("$<$<COMPILE_LANGUAGE:CXX>:/EHsc>" "/MP" "/utf-8")
    add_link_options(
        "/ignore:4099"
        "$<$<CONFIG:Debug>:/INCREMENTAL>"
        "$<$<CONFIG:Debug>:/DEBUG:FASTLINK>"
        "$<$<CONFIG:Release>:/INCREMENTAL:NO>"
        "$<$<CONFIG:Release>:/OPT:REF>"
        "$<$<CONFIG:Release>:/OPT:ICF>"
    )
    if(CMAKE_MSVC_RUNTIME_LIBRARY STREQUAL "MultiThreadedDLL")
        # Windows Debug keeps Godot diagnostics but uses the release STL ABI
        # shared by the extension, provider archives and vcpkg dependencies.
        add_compile_options("$<$<COMPILE_LANGUAGE:CXX>:/U_DEBUG>")
        add_compile_definitions(_ITERATOR_DEBUG_LEVEL=0)
    endif()
    # windows.h (pulled in transitively by the KiriKiri engine, the psdfile
    # adapter, and the impacto host) exports min/max macros that mangle
    # std::min and std::numeric_limits<...>::max(). Define NOMINMAX globally
    # for the MSVC build so every target is protected.
    add_compile_definitions(NOMINMAX)
endif()

# Godot is the product app shell on the wired platforms. This native build
# produces engine libraries and the GDExtension host, not standalone launchers.

if(IOS AND AETHERKIRI_ENABLE_ENTISGLS)
    # FreeType, PNG and game hooks must resolve the same directory-scoped
    # imported target; separate copies produce duplicate iOS link inputs.
    find_package(ZLIB REQUIRED)
endif()
# Share the imported targets that KiriKiri maps to optimized codecs. Otherwise
# a provider linked earlier can supply the unoptimized Debug implementation
# of the same symbols, including WebPDecode, to the entire extension.
if(AETHERKIRI_ENABLE_KRKR2 AND NOT WIN32)
    find_package(WebP CONFIG REQUIRED)
    find_package(lz4 CONFIG REQUIRED)
    if(TARGET LZ4::lz4_static)
        get_target_property(_lz4_release LZ4::lz4_static IMPORTED_LOCATION_RELEASE)
        if(_lz4_release)
            set_property(TARGET LZ4::lz4_static PROPERTY MAP_IMPORTED_CONFIG_DEBUG Release)
        endif()
    endif()
endif()
add_subdirectory(bridge/game_hooks)

# Keep the conditions for the audio consumers and their single process-wide
# ALC_SOFT_system_events callback in sync, including test-only builds.
set(_build_siglus OFF)
set(_build_mages OFF)
if(NOT (WEB OR EMSCRIPTEN))
    if(AETHERKIRI_ENABLE_SIGLUS AND BUILD_GODOT_EXTENSION)
        set(_build_siglus ON)
    endif()
    if(AETHERKIRI_ENABLE_MAGES AND (BUILD_GODOT_EXTENSION OR AETHERKIRI_BUILD_NATIVE_RUNTIME_TESTS))
        set(_build_mages ON)
    endif()
endif()
if(AETHERKIRI_ENABLE_KRKR2 OR _build_siglus OR _build_mages)
    add_subdirectory(bridge/openal)
endif()

# The krkr2 engine repository defines the engine targets (external/, core/,
# plugins/); its integration glue stays in bridge/krkr2_runtime.
if(AETHERKIRI_ENABLE_KRKR2)
    if(NOT EXISTS "${AETHERKIRI_KRKR_DIR}/CMakeLists.txt")
        message(FATAL_ERROR "Initialize packages/AetherKrkr or set AETHERKIRI_KRKR_DIR to a KiriKiri checkout.")
    endif()
    add_subdirectory("${AETHERKIRI_KRKR_DIR}" "${CMAKE_BINARY_DIR}/packages/AetherKrkr")
    # PSD's vendored parser uses multicharacter literals for its FourCC tags.
    foreach(psd_target psdparse psdfile)
        if(TARGET ${psd_target})
            target_compile_options(${psd_target} PRIVATE
                "$<$<COMPILE_LANG_AND_ID:CXX,GNU>:-Wno-multichar>")
        endif()
    endforeach()
endif()

# AetherInternal contributes sources to public targets but does not own the
# obfuscation policy. Register only package-owned source units for protected
# iOS Release builds.
if(IOS AND AETHERKIRI_INTERNAL_ENABLED AND AETHERKIRI_ENABLE_CODE_OBFUSCATION)
    file(GLOB_RECURSE AETHERKIRI_INTERNAL_EMOTE_SOURCES CONFIGURE_DEPENDS
        "${AETHERKIRI_INTERNAL_DIR}/src/emote/*.cpp")
    file(GLOB_RECURSE AETHERKIRI_INTERNAL_PSB_SOURCES CONFIGURE_DEPENDS
        "${AETHERKIRI_INTERNAL_DIR}/src/psbfile/*.cpp")
    file(GLOB_RECURSE AETHERKIRI_INTERNAL_PLUGIN_SOURCES CONFIGURE_DEPENDS
        "${AETHERKIRI_INTERNAL_DIR}/src/plugins/*.cpp"
        "${AETHERKIRI_INTERNAL_DIR}/src/krkr2_plugins/*.cpp"
        "${AETHERKIRI_INTERNAL_DIR}/src/live2d/*.cpp")
    if(TARGET motionplayer AND AETHERKIRI_INTERNAL_EMOTE_SOURCES)
        aetherkiri_protect_internal_sources(motionplayer
            ${AETHERKIRI_INTERNAL_EMOTE_SOURCES})
    endif()
    if(TARGET psbfile AND AETHERKIRI_INTERNAL_PSB_SOURCES)
        aetherkiri_protect_internal_sources(psbfile
            ${AETHERKIRI_INTERNAL_PSB_SOURCES})
    endif()
    if(TARGET krkr2plugin AND AETHERKIRI_INTERNAL_PLUGIN_SOURCES)
        aetherkiri_protect_internal_sources(krkr2plugin
            ${AETHERKIRI_INTERNAL_PLUGIN_SOURCES})
    endif()
endif()

set(AETHERKIRI_BUILD_NATIVE_ONSCRIPTER_TESTS OFF)
if(ENABLE_TESTS AND AETHERKIRI_ENABLE_ONSCRIPTER AND
   NOT (IOS OR ANDROID OR WEB OR EMSCRIPTEN))
    # The provider contract links the real ONS runtime and runtime registry.
    # Keep those targets available in the native test-only configuration used
    # by CI even when product bridge targets are otherwise disabled.
    set(AETHERKIRI_BUILD_NATIVE_ONSCRIPTER_TESTS ON)
endif()

# The KiriKiri runtime glue owns the legacy engine implementation and the
# krkr2core/krkr2plugin linkage; the Godot extension host links the glue and
# installs its engine_legacy_* surface into engine_api through the legacy
# services table (Phase 2d link flip — engine_api itself never links it).
if(BUILD_ENGINE_API OR BUILD_NATIVE_HOST OR AETHERKIRI_BUILD_NATIVE_RUNTIME_TESTS OR AETHERKIRI_ENABLE_RFVP)
    if(AETHERKIRI_ENABLE_KRKR2)
        add_subdirectory(${CMAKE_CURRENT_SOURCE_DIR}/bridge/krkr2_runtime)
    endif()
    add_subdirectory(${CMAKE_CURRENT_SOURCE_DIR}/abi)
endif()


if(AETHERKIRI_ENABLE_ONSCRIPTER AND
   (BUILD_GODOT_EXTENSION OR BUILD_NATIVE_HOST OR AETHERKIRI_BUILD_NATIVE_ONSCRIPTER_TESTS))
    add_subdirectory(${CMAKE_CURRENT_SOURCE_DIR}/bridge/onscripter_runtime)
endif()
if(AETHERKIRI_ENABLE_SYSTEMNNN AND (BUILD_GODOT_EXTENSION OR BUILD_NATIVE_HOST OR AETHERKIRI_BUILD_NATIVE_RUNTIME_TESTS)
   AND (APPLE OR ANDROID OR CMAKE_SYSTEM_NAME STREQUAL "Linux") AND NOT (WEB OR EMSCRIPTEN))
    add_subdirectory(bridge/systemnnn_runtime)
endif()
if(AETHERKIRI_ENABLE_SHIINARIO AND (BUILD_GODOT_EXTENSION OR BUILD_NATIVE_HOST OR AETHERKIRI_BUILD_NATIVE_RUNTIME_TESTS)
   AND NOT (WEB OR EMSCRIPTEN))
    add_subdirectory(bridge/shiinario_runtime)
endif()
if(BUILD_GODOT_EXTENSION OR BUILD_NATIVE_HOST OR AETHERKIRI_BUILD_NATIVE_RUNTIME_TESTS)
    add_subdirectory(bridge/game_detection)
endif()
if(AETHERKIRI_ENABLE_LIVEMAKER AND (BUILD_GODOT_EXTENSION OR BUILD_NATIVE_HOST))
    add_subdirectory(bridge/livemaker_runtime)
endif()
set(AETHERKIRI_ALICESOFT_BUNDLE ON)
if(AETHERKIRI_ENABLE_SYSTEM3 AND (BUILD_GODOT_EXTENSION OR BUILD_NATIVE_HOST OR ENABLE_TESTS) AND
   (APPLE OR ANDROID OR UNIX) AND NOT (WEB OR EMSCRIPTEN))
    add_subdirectory(${CMAKE_CURRENT_SOURCE_DIR}/bridge/system3_runtime)
endif()
if(AETHERKIRI_ENABLE_XSYSTEM35 AND (BUILD_GODOT_EXTENSION OR BUILD_NATIVE_HOST OR ENABLE_TESTS) AND
   (APPLE OR ANDROID OR UNIX) AND NOT (WEB OR EMSCRIPTEN))
    add_subdirectory(${CMAKE_CURRENT_SOURCE_DIR}/bridge/xsystem35_runtime)
endif()
if(TARGET aether_system3_runtime OR TARGET aether_xsystem35_runtime)
    add_subdirectory(${CMAKE_CURRENT_SOURCE_DIR}/bridge/alicesoft_runtime)
endif()
if(AETHERKIRI_ENABLE_XSYSTEM4 AND (BUILD_GODOT_EXTENSION OR ENABLE_TESTS) AND
   (APPLE OR ANDROID OR UNIX) AND NOT (WEB OR EMSCRIPTEN))
    add_subdirectory(${CMAKE_CURRENT_SOURCE_DIR}/bridge/xsystem4_runtime)
endif()
if(_build_siglus)
    add_subdirectory(bridge/siglus_runtime)
endif()
if(_build_mages)
    add_subdirectory(bridge/mages_runtime)
endif()
if(AETHERKIRI_ENABLE_CMVS AND (BUILD_GODOT_EXTENSION OR ENABLE_TESTS) AND
   (APPLE OR ANDROID OR CMAKE_SYSTEM_NAME STREQUAL "Linux") AND NOT (WEB OR EMSCRIPTEN))
    add_subdirectory(packages/AetherCMVS/integrations/aether)
endif()
# The Rust provider has targets for Linux, Apple, Android, and Emscripten.
# Keep it out of unsupported native targets, but do not make Linux the only
# product platform that can register Minori.
if(AETHERKIRI_ENABLE_MINORI AND (BUILD_GODOT_EXTENSION OR BUILD_NATIVE_HOST) AND
    (LINUX OR APPLE OR ANDROID OR EMSCRIPTEN))
    add_subdirectory(${AETHERKIRI_MINORI_DIR})
endif()
if(AETHERKIRI_ENABLE_EXHIBIT AND (BUILD_GODOT_EXTENSION OR ENABLE_TESTS))
    if(EXISTS "${AETHERKIRI_EXHIBIT_DIR}/integrations/aether/CMakeLists.txt")
        if(AETHERKIRI_INTERNAL_ENABLED AND COMMAND aetherinternal_get_archive_target)
            aetherinternal_get_archive_target(AETHER_EXHIBIT_ARCHIVE_TARGET)
        endif()
        add_subdirectory("${AETHERKIRI_EXHIBIT_DIR}" packages/exhibit-core)
        add_subdirectory("${AETHERKIRI_EXHIBIT_DIR}/integrations/aether" bridge/exhibit)
    else()
        message(STATUS "ExHIBIT package unavailable in this checkout")
    endif()
endif()
# Resolve Luca's packaged SDL3 before EntisGLS defines its private SDL3 aliases.
# Linking that embedded copy twice registers duplicate Cocoa classes on macOS.
if(AETHERKIRI_ENABLE_LUCA)
    if(NOT TARGET engine_api OR NOT EXISTS "${AETHERKIRI_LUCA_DIR}/CMakeLists.txt")
        message(FATAL_ERROR "Luca requires engine_api and packages/AetherLuca or AETHERKIRI_LUCA_DIR")
    endif()
    add_subdirectory("${AETHERKIRI_LUCA_DIR}" "${CMAKE_BINARY_DIR}/luca")
endif()
if(AETHERKIRI_ENABLE_ENTISGLS AND (BUILD_GODOT_EXTENSION OR ENABLE_TESTS) AND
   NOT (WEB OR EMSCRIPTEN))
    option(AETHERKIRI_BUILD_ENTISGLS_TESTS "Build asset-free EntisGLS regression tests" ${ENABLE_TESTS})
    add_subdirectory(${CMAKE_CURRENT_SOURCE_DIR}/bridge/entisgls_runtime)
endif()
if(AETHERKIRI_ENABLE_N2SYSTEM AND (BUILD_GODOT_EXTENSION OR BUILD_NATIVE_HOST OR ENABLE_TESTS))
    add_subdirectory(${CMAKE_CURRENT_SOURCE_DIR}/bridge/n2system_runtime)
endif()
if(AETHERKIRI_INTERNAL_ENABLED)
    aetherinternal_add_runtime_providers("${CMAKE_CURRENT_SOURCE_DIR}")
endif()
if(AETHERKIRI_ENABLE_MAJIRO AND (BUILD_GODOT_EXTENSION OR ENABLE_TESTS))
    add_subdirectory(bridge/majiro_runtime)
endif()
if(AETHERKIRI_ENABLE_RFVP)
    add_subdirectory(${CMAKE_CURRENT_SOURCE_DIR}/bridge/rfvp_runtime)
endif()
# Export helpers consume only this configuration's enabled host package.
set(_n2_publish "")
if(TARGET aether_n2system_runtime)
    get_target_property(_n2_publish aether_n2system_runtime AETHERKIRI_N2SYSTEM_PUBLISH_DIR)
endif()
file(GENERATE OUTPUT "${CMAKE_BINARY_DIR}/n2system-runtime-publish.txt"
    CONTENT "${_n2_publish}\n")
unset(_n2_publish)
if(AETHERKIRI_ENABLE_WA2 AND (BUILD_GODOT_EXTENSION OR BUILD_NATIVE_HOST))
    if(NOT TARGET engine_api)
        message(FATAL_ERROR "The WA2 runtime requires the engine_api target")
    endif()
    add_library(aetherkiri_wa2_runtime STATIC)
    target_compile_features(aetherkiri_wa2_runtime PRIVATE cxx_std_17)
    target_include_directories(aetherkiri_wa2_runtime PRIVATE "${CMAKE_SOURCE_DIR}/abi/include")
    target_link_libraries(aetherkiri_wa2_runtime PRIVATE engine_api)
    aether_leafttt_add_wa2_sources(aetherkiri_wa2_runtime)
    if(MSVC)
        set_property(TARGET aetherkiri_wa2_runtime PROPERTY
            MSVC_RUNTIME_LIBRARY "MultiThreadedDLL")
        target_compile_options(aetherkiri_wa2_runtime PRIVATE /U_DEBUG)
    endif()
endif()

set(AETHERKIRI_NATIVE_HOST_FOR_GODOT OFF)
if(BUILD_GODOT_EXTENSION AND
   (TARGET aether_krkr2_runtime OR TARGET aether_onscripter_runtime OR
    TARGET aether_system3_runtime OR TARGET aether_xsystem35_runtime OR
    TARGET aetherkiri_wa2_runtime OR TARGET aether_minori_runtime OR TARGET aether_n2system_runtime OR
    TARGET aether_systemnnn_runtime OR TARGET aether_shiinario_runtime OR TARGET aether_livemaker_runtime OR
    TARGET aether_luca_runtime) AND
   CMAKE_SYSTEM_NAME MATCHES "^(Darwin|iOS|Android|Linux)$")
    set(AETHERKIRI_NATIVE_HOST_FOR_GODOT ON)
endif()
if(TARGET aether_game_detection)
    add_subdirectory(bridge/native_host)
endif()
if(BUILD_GODOT_EXTENSION)
    add_subdirectory(${CMAKE_CURRENT_SOURCE_DIR}/bridge/godot_extension)
endif()

if(ENABLE_TESTS AND NOT (IOS OR ANDROID OR WEB OR EMSCRIPTEN))
    if(EXISTS "${CMAKE_CURRENT_SOURCE_DIR}/tests/CMakeLists.txt")
        add_subdirectory(tests)
    endif()
endif()

if(AETHERKIRI_BUILD_QLIE_TESTS)
    set(AETHERELIQ_TEST_AETHER_ROOT "${CMAKE_CURRENT_SOURCE_DIR}")
    aethereliq_add_tests()
endif()

if(BUILD_TOOLS AND NOT (IOS OR ANDROID OR WEB OR EMSCRIPTEN))
    add_subdirectory(tools)
endif()
