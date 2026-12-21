cmake_minimum_required(VERSION 3.28)
if(NOT DEFINED AETHERKIRI_XSYSTEM35_DIR)
    get_filename_component(AETHERKIRI_XSYSTEM35_DIR "${CMAKE_CURRENT_LIST_DIR}/../../packages/AetherSystem35" ABSOLUTE)
endif()
if(NOT EXISTS "${AETHERKIRI_XSYSTEM35_DIR}/src/embedded.c")
    message(FATAL_ERROR "Initialize packages/AetherSystem35 on its Aether embedding branch")
endif()

find_package(ZLIB REQUIRED)
find_package(SDL3 CONFIG REQUIRED)
find_package(SDL3_mixer CONFIG REQUIRED)
find_package(Freetype REQUIRED)
find_package(WebP CONFIG REQUIRED)
find_package(Threads REQUIRED)
find_package(Iconv REQUIRED)
find_package(uchardet CONFIG REQUIRED)

add_library(aether_xsystem35_sdl3 INTERFACE)
target_link_libraries(aether_xsystem35_sdl3 INTERFACE SDL3::SDL3)

enable_language(ASM)
set(generated "${CMAKE_CURRENT_BINARY_DIR}/generated")
file(MAKE_DIRECTORY "${generated}")
set(soundfont "${AETHERKIRI_XSYSTEM35_DIR}/soundfonts/TimGM6mb.sf2")
configure_file(src/embedded_soundfont.S.in "${generated}/embedded_soundfont.S" @ONLY)
set_source_files_properties("${generated}/embedded_soundfont.S" PROPERTIES OBJECT_DEPENDS "${soundfont}")
set(PACKAGE xsystem35)
set(XSYSTEM35_VERSION 2.20.0)
set(XSYSTEM35_SDL_VERSION 3)
set(HAVE_MMAP 1)
set(HAVE_WEBP 1)
set(DEFAULT_PLAYLIST_PATH playlist.txt)
configure_file("${AETHERKIRI_XSYSTEM35_DIR}/config.h.in" "${generated}/config.h")
add_custom_command(OUTPUT "${generated}/nls_catalog.h"
    COMMAND "${CMAKE_COMMAND}" "-DPO_DIR=${AETHERKIRI_XSYSTEM35_DIR}/po"
        -DLANGUAGES=ja "-DOUTPUT=${generated}/nls_catalog.h"
        -P "${AETHERKIRI_XSYSTEM35_DIR}/po/generate_nls_catalog.cmake"
    DEPENDS "${AETHERKIRI_XSYSTEM35_DIR}/po/ja.po"
        "${AETHERKIRI_XSYSTEM35_DIR}/po/generate_nls_catalog.cmake"
    VERBATIM)

# Use the same source sets as upstream, without its standalone executable,
# desktop debugger, platform window or platform-specific audio front ends.
file(GLOB sources CONFIGURE_DEPENDS "${AETHERKIRI_XSYSTEM35_DIR}/src/*.c")
list(FILTER sources EXCLUDE REGEX "(_test|src_tests|nanojpeg|debug[^/]*|midi\.[^/]*|mixer\.[^/]*|pcm\.[^/]*|bgm\.[^/]*|cdrom\.emscripten)\\.c$")
list(APPEND sources
    "${AETHERKIRI_XSYSTEM35_DIR}/src/microui/microui.c"
    "${generated}/embedded_soundfont.S"
    "${AETHERKIRI_XSYSTEM35_DIR}/src/midi.tsf.c"
    "${AETHERKIRI_XSYSTEM35_DIR}/src/mixer.sdl3mixer.c"
    "${AETHERKIRI_XSYSTEM35_DIR}/src/pcm.sdlmixer.c"
    "${AETHERKIRI_XSYSTEM35_DIR}/src/bgm.sdlmixer.c")
file(STRINGS "${AETHERKIRI_XSYSTEM35_DIR}/modules/CMakeLists.txt" module_lines REGEX "^[ ]+[^ ]+\\.c$")
set(modules "")
foreach(line IN LISTS module_lines)
    string(STRIP "${line}" relative)
    list(APPEND modules "${AETHERKIRI_XSYSTEM35_DIR}/modules/${relative}")
endforeach()
add_library(aether_xsystem35_core STATIC ${sources} ${modules} "${generated}/nls_catalog.h")
target_compile_definitions(aether_xsystem35_core PRIVATE XSYSTEM35_EMBEDDED XSYSTEM35_BUNDLED_SOUNDFONT SDL_MAIN_HANDLED _DEFAULT_SOURCE)
target_compile_options(aether_xsystem35_core PRIVATE -Wno-pointer-sign
    "$<$<COMPILE_LANGUAGE:C>:-include;${AETHERKIRI_XSYSTEM35_DIR}/src/embedded_io.h>")
target_include_directories(aether_xsystem35_core PRIVATE "${generated}"
    "${AETHERKIRI_XSYSTEM35_DIR}/src" "${AETHERKIRI_XSYSTEM35_DIR}/modules"
    "${AETHERKIRI_XSYSTEM35_DIR}/modules/lib")
target_link_libraries(aether_xsystem35_core PRIVATE
    SDL3::SDL3
    $<IF:$<TARGET_EXISTS:SDL3_mixer::SDL3_mixer>,SDL3_mixer::SDL3_mixer,SDL3_mixer::SDL3_mixer-static>
    Freetype::Freetype ZLIB::ZLIB WebP::webp Iconv::Iconv)
set_target_properties(aether_xsystem35_core PROPERTIES POSITION_INDEPENDENT_CODE ON)
if(UNIX AND NOT APPLE)
    target_link_libraries(aether_xsystem35_core PRIVATE m)
endif()

option(AETHERKIRI_ALICESOFT_BUNDLE "Link provider into the shared AliceSoft SDL3 runtime image" OFF)
# Isolate SDL3 and engine symbols inside a dedicated dynamic library when built
# standalone; the superbuild bundles System 3 and 3.5 into aether_alicesoft_runtime.
if(AETHERKIRI_ALICESOFT_BUNDLE)
    add_library(aether_xsystem35_runtime STATIC src/xsystem35_runtime_provider.cpp)
    set_target_properties(aether_xsystem35_runtime PROPERTIES POSITION_INDEPENDENT_CODE ON)
else()
    add_library(aether_xsystem35_runtime SHARED src/xsystem35_runtime_provider.cpp)
endif()
target_compile_features(aether_xsystem35_runtime PRIVATE cxx_std_17)
target_include_directories(aether_xsystem35_runtime PUBLIC "${CMAKE_CURRENT_LIST_DIR}/include"
    PRIVATE "${CMAKE_CURRENT_LIST_DIR}/../../abi/include" "${generated}" "${AETHERKIRI_XSYSTEM35_DIR}/src")
target_link_libraries(aether_xsystem35_runtime PRIVATE aether_xsystem35_core Threads::Threads uchardet::libuchardet
    SDL3::SDL3
    $<IF:$<TARGET_EXISTS:SDL3_mixer::SDL3_mixer>,SDL3_mixer::SDL3_mixer,SDL3_mixer::SDL3_mixer-static>)
set_target_properties(aether_xsystem35_runtime PROPERTIES
    CXX_VISIBILITY_PRESET hidden
    C_VISIBILITY_PRESET hidden
    VISIBILITY_INLINES_HIDDEN YES)
if(NOT AETHERKIRI_ALICESOFT_BUNDLE)
    if(APPLE)
        target_link_options(aether_xsystem35_runtime PRIVATE
            "LINKER:-exported_symbol,_aetherkiri_xsystem35_get_runtime_provider")
        set_target_properties(aether_xsystem35_runtime PROPERTIES
            BUILD_WITH_INSTALL_RPATH TRUE
            INSTALL_RPATH "@loader_path")
    elseif(UNIX)
        target_link_options(aether_xsystem35_runtime PRIVATE
            "LINKER:--exclude-libs,ALL"
            "LINKER:-z,defs")
        set_target_properties(aether_xsystem35_runtime PROPERTIES
            BUILD_WITH_INSTALL_RPATH TRUE
            INSTALL_RPATH "$ORIGIN")
    endif()
endif()
