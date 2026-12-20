cmake_minimum_required(VERSION 3.20)

set(_shiinario_dir "${AETHERKIRI_SHIINARIO_DIR}")
if(NOT EXISTS "${_shiinario_dir}/native/CMakeLists.txt")
    message(FATAL_ERROR "Initialize packages/AetherShiinaRio or disable AETHERKIRI_ENABLE_SHIINARIO")
endif()

set(_shiinario_data_dir "${_shiinario_dir}/src/OpenShiina.Core/Data")
if(NOT EXISTS "${_shiinario_data_dir}/Formats.Json" OR NOT EXISTS "${_shiinario_data_dir}/ScnOps")
    message(FATAL_ERROR "packages/AetherShiinaRio is missing src/OpenShiina.Core/Data (Formats.Json / ScnOps)")
endif()

# Build only the static core/audio libraries from upstream native/ (no CLI tools or bare shared lib).
# ShiinaRio uses headers, not C++20 modules; CMake 4.x can otherwise auto-discover
# the host's libstdc++ module files when cross-compiling (e.g. for Android).
set(CMAKE_CXX_SCAN_FOR_MODULES OFF)
set(CMAKE_CXX_MODULE_STD OFF)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
add_subdirectory("${_shiinario_dir}/native" "${CMAKE_CURRENT_BINARY_DIR}/openshiina" EXCLUDE_FROM_ALL)
foreach(_shiinario_target miniz audio_codecs openshiina_core openshiina_audio)
    if(TARGET ${_shiinario_target})
        set_target_properties(${_shiinario_target} PROPERTIES CXX_SCAN_FOR_MODULES OFF)
    endif()
endforeach()
unset(_shiinario_target)

# Pack Formats.Json and ScnOps/*.tsv into a single zlib-compressed source so the provider
# works identically on desktop, Android, and iOS without extra packaging scripts.
find_package(Python3 REQUIRED COMPONENTS Interpreter)
file(GLOB _shiinario_op_tables CONFIGURE_DEPENDS "${_shiinario_data_dir}/ScnOps/*.tsv")
set(_shiinario_embedded_cpp "${CMAKE_CURRENT_BINARY_DIR}/shiinario_embedded_data.cpp")
add_custom_command(
    OUTPUT "${_shiinario_embedded_cpp}"
    COMMAND "${Python3_EXECUTABLE}" "${CMAKE_CURRENT_SOURCE_DIR}/embed_data.py"
        "${_shiinario_data_dir}"
        "${_shiinario_embedded_cpp}"
    DEPENDS
        "${CMAKE_CURRENT_SOURCE_DIR}/embed_data.py"
        "${_shiinario_data_dir}/Formats.Json"
        ${_shiinario_op_tables}
    COMMENT "Embedding ShiinaRio format and opcode tables"
    VERBATIM
)

find_package(Freetype REQUIRED)
find_package(SDL2 CONFIG REQUIRED)
find_package(nlohmann_json CONFIG REQUIRED)

add_library(aether_shiinario_runtime STATIC
    src/shiinario_runtime.cpp
    src/freetype_fonts.cpp
    src/embedded_data.cpp
    "${_shiinario_embedded_cpp}"
    "${_shiinario_dir}/native/src/api/Engine.cpp"
)

target_include_directories(aether_shiinario_runtime
    PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}/include"
    PRIVATE
        "${CMAKE_CURRENT_SOURCE_DIR}/src"
        "${_shiinario_dir}/native/include"
        "${_shiinario_dir}/native/src"
)

target_compile_features(aether_shiinario_runtime PRIVATE cxx_std_20)
set_target_properties(aether_shiinario_runtime PROPERTIES CXX_SCAN_FOR_MODULES OFF)
# Match Engine.cpp's unvalued #define so headers see exports without -Wmacro-redefined.
target_compile_definitions(aether_shiinario_runtime PRIVATE "OPENSHIINA_BUILDING=")

# Engine.cpp uses std::format; match upstream's C++20/MSVC/FP rules.
if(MSVC)
    target_compile_options(aether_shiinario_runtime PRIVATE /utf-8 /permissive- /fp:precise)
    target_compile_definitions(aether_shiinario_runtime PRIVATE _CRT_SECURE_NO_WARNINGS)
else()
    target_compile_options(aether_shiinario_runtime PRIVATE -ffp-contract=off -fwrapv)
endif()

set(_shiinario_sdl_target $<IF:$<TARGET_EXISTS:SDL2::SDL2>,SDL2::SDL2,SDL2::SDL2-static>)
target_link_libraries(aether_shiinario_runtime
    PUBLIC
        engine_api
    PRIVATE
        openshiina_core
        openshiina_audio
        miniz
        Freetype::Freetype
        ${_shiinario_sdl_target}
        nlohmann_json::nlohmann_json
)
unset(_shiinario_sdl_target)
unset(_shiinario_op_tables)
unset(_shiinario_embedded_cpp)
unset(_shiinario_data_dir)
unset(_shiinario_dir)
