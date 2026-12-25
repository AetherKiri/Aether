cmake_minimum_required(VERSION 3.28)
if(NOT DEFINED AETHERKIRI_SYSTEM3_DIR)
    get_filename_component(AETHERKIRI_SYSTEM3_DIR "${CMAKE_CURRENT_LIST_DIR}/../../packages/AetherSystem3" ABSOLUTE)
endif()
if(NOT EXISTS "${AETHERKIRI_SYSTEM3_DIR}/src/embedded.cpp")
    message(FATAL_ERROR "Initialize packages/AetherSystem3 on its Aether embedding branch")
endif()
if(NOT EXISTS "${AETHERKIRI_SYSTEM3_DIR}/deps/ymfm/src/ymfm_opn.cpp")
    message(FATAL_ERROR "Initialize packages/AetherSystem3 recursively (deps/ymfm)")
endif()
find_package(SDL3 CONFIG REQUIRED)
find_package(SDL3_ttf CONFIG REQUIRED)
find_package(Threads REQUIRED)

add_library(aether_system3_sdl3 INTERFACE)
target_link_libraries(aether_system3_sdl3 INTERFACE SDL3::SDL3)

set(core "${AETHERKIRI_SYSTEM3_DIR}")
file(GLOB vm_sources CONFIGURE_DEPENDS "${core}/src/sys/*.cpp")
list(FILTER vm_sources EXCLUDE REGEX "/mako_midi\\.cpp$")
add_library(aether_system3_core STATIC
    ${vm_sources}
    "${core}/src/embedded.cpp"
    "${core}/src/config.cpp"
    "${core}/src/fileio.cpp"
    "${core}/src/resource.cpp"
    "${core}/src/encoding.cpp"
    "${core}/src/texthook.cpp"
    "${core}/src/generic/nact_generic.cpp"
    "${core}/src/generic/mako_sdl3.cpp"
    "${core}/src/fm/makofm.cpp"
    "${core}/src/fm/mako_ymfm.cpp"
    "${core}/deps/ymfm/src/ymfm_opn.cpp"
    "${core}/deps/ymfm/src/ymfm_adpcm.cpp"
    "${core}/deps/ymfm/src/ymfm_ssg.cpp")
target_compile_features(aether_system3_core PRIVATE cxx_std_17)
target_compile_definitions(aether_system3_core PRIVATE SYSTEM3_EMBEDDED
    SYSTEM3_SDL_VERSION=3 SDL_MAIN_HANDLED RESOURCE_PATH="")
target_compile_options(aether_system3_core PRIVATE
    -include "${core}/src/embedded_symbols.h")
target_include_directories(aether_system3_core PRIVATE
    "${core}/src" "${core}/src/sys" "${core}/deps/ymfm/src"
    "${core}/deps/dr_libs" "${core}/deps/stb")
set_source_files_properties("${core}/src/sys/music_decoder.cpp" PROPERTIES COMPILE_OPTIONS "-w")
target_link_libraries(aether_system3_core PRIVATE
    SDL3::SDL3
    SDL3_ttf::SDL3_ttf)
set_target_properties(aether_system3_core PROPERTIES POSITION_INDEPENDENT_CODE ON)

option(AETHERKIRI_ALICESOFT_BUNDLE "Link provider into the shared AliceSoft SDL3 runtime image" OFF)
# Isolate SDL3 and engine symbols inside a dedicated dynamic library when built
# standalone; the superbuild bundles System 3 and 3.5 into aether_alicesoft_runtime.
if(AETHERKIRI_ALICESOFT_BUNDLE)
    add_library(aether_system3_runtime STATIC src/system3_runtime_provider.cpp)
    set_target_properties(aether_system3_runtime PROPERTIES POSITION_INDEPENDENT_CODE ON)
else()
    add_library(aether_system3_runtime SHARED src/system3_runtime_provider.cpp)
endif()
target_compile_features(aether_system3_runtime PRIVATE cxx_std_17)
target_compile_definitions(aether_system3_runtime PRIVATE SYSTEM3_SDL_VERSION=3)
target_include_directories(aether_system3_runtime PUBLIC "${CMAKE_CURRENT_LIST_DIR}/include"
    PRIVATE "${CMAKE_CURRENT_LIST_DIR}/../../abi/include" "${core}/src")
target_link_libraries(aether_system3_runtime PRIVATE aether_system3_core Threads::Threads
    SDL3::SDL3)
set_target_properties(aether_system3_runtime PROPERTIES
    CXX_VISIBILITY_PRESET hidden
    C_VISIBILITY_PRESET hidden
    VISIBILITY_INLINES_HIDDEN YES)
if(NOT AETHERKIRI_ALICESOFT_BUNDLE)
    if(APPLE)
        target_link_options(aether_system3_runtime PRIVATE
            "LINKER:-exported_symbol,_aetherkiri_system3_get_runtime_provider")
        set_target_properties(aether_system3_runtime PROPERTIES
            BUILD_WITH_INSTALL_RPATH TRUE
            INSTALL_RPATH "@loader_path")
    elseif(UNIX)
        target_link_options(aether_system3_runtime PRIVATE
            "LINKER:--exclude-libs,ALL"
            "LINKER:-z,defs")
        set_target_properties(aether_system3_runtime PROPERTIES
            BUILD_WITH_INSTALL_RPATH TRUE
            INSTALL_RPATH "$ORIGIN")
    endif()
endif()
