cmake_minimum_required(VERSION 3.28)

project(aether_mages_runtime LANGUAGES C CXX)

# The MAGES. runtime is embedded exactly like the other runtime packages:
# the AetherMAGES submodule (the impacto engine plus its host bridge) is
# compiled by this build into the platform's host library, and the
# engine data tree is staged into the build tree for the provider to boot
# from. There is no separately prebuilt host package.
#
#   packages/AetherMAGES/            impacto sources (IMPACTO_BUILD_HOST=ON)
#   ${CMAKE_BINARY_DIR}/mages-data/  gamedefinitions.lua, profiles/,
#                                    resources/, shaders/
set(MAGES_HOST_SOURCE "${AETHERKIRI_MAGES_DIR}")
if(NOT EXISTS "${MAGES_HOST_SOURCE}/src/host/impacto_host.cpp")
    message(STATUS
        "AetherMAGES submodule unavailable at ${MAGES_HOST_SOURCE}; "
        "the MAGES. runtime provider is skipped "
        "(git submodule update --init packages/AetherMAGES)")
    return()
endif()

find_package(OpenAL CONFIG REQUIRED)
set(mages_standalone_apple OFF)
set(mages_standalone_android OFF)
if(BUILD_NATIVE_HOST AND NOT BUILD_GODOT_EXTENSION AND
   (CMAKE_SYSTEM_NAME STREQUAL "Darwin" OR (IOS AND BUILD_FLUTTER_IOS_HOST)))
    set(mages_standalone_apple ON)
    enable_language(OBJCXX)
    add_subdirectory(metal)
endif()
if(ANDROID AND BUILD_FLUTTER_ANDROID_HOST AND NOT BUILD_GODOT_EXTENSION)
    set(mages_standalone_android ON)
    add_subdirectory(gles)
endif()

# Build the embedded impacto host library from the submodule. The option
# values are set before add_subdirectory so impacto's own CMakeLists picks
# them up: host GPU commands + FIFO audio with no install rules
# (this build stages the library and the data tree itself).
set(IMPACTO_BUILD_HOST ON)
set(IMPACTO_EMBEDDED ON)
# Build the vendored LibAtrac9 decoder as a static archive so it links into
# the impacto library (static or a desktop shared image) instead of shipping
# a separate libatrac9.so/.dylib the host packaging would have to stage.
set(LIBATRAC9_BUILD_SHARED OFF)
# Apple's mobile archive tooling needs native objects in the embedded codec.
set(LIBATRAC9_ENABLE_IPO OFF)
if(ANDROID)
    # Impacto's bundled libraries use headers. CMake 4.5 can otherwise
    # auto-discover the host's libstdc++ modules when targeting Android.
    set(CMAKE_CXX_SCAN_FOR_MODULES OFF)
endif()
if(mages_standalone_android OR
   (mages_standalone_apple AND (BUILD_FLUTTER_MACOS_HOST OR BUILD_FLUTTER_IOS_HOST)))
    # FetchContent uses the first declaration. Pin the decoder verified in
    # Flutter releases before Impacto declares its moving master branch.
    include(FetchContent)
    set(_libatrac9_patches "${MAGES_HOST_SOURCE}/vendor/patches/LibAtrac9")
    FetchContent_Declare(libatrac9
        GIT_REPOSITORY "https://github.com/Thealexbarney/LibAtrac9.git"
        GIT_TAG "efca2e3af35562a09a9bb6deed90e45b4b824dc4"
        PATCH_COMMAND "${CMAKE_COMMAND}" -E copy
            "${_libatrac9_patches}/CMakeLists.txt" <SOURCE_DIR>/CMakeLists.txt
        COMMAND "${CMAKE_COMMAND}" -E copy
            "${_libatrac9_patches}/libatrac9.h" <SOURCE_DIR>/C/src/libatrac9.h
        SYSTEM
        EXCLUDE_FROM_ALL
    )
endif()
add_subdirectory("${MAGES_HOST_SOURCE}" "${CMAKE_BINARY_DIR}/aethermages-impacto")

# Existing FetchContent trees may still contain the earlier codec patch.
if(TARGET atrac9)
    set_property(TARGET atrac9 PROPERTY INTERPROCEDURAL_OPTIMIZATION FALSE)
endif()

# Stage the engine data tree impacto boots from (the host bridge chdirs into
# the data dir, so shaders/ must sit next to gamedefinitions.lua; in the
# impacto repository they live under src/shaders). copy_directory_if_different
# keeps this incremental across builds and submodule bumps.
set(MAGES_DATA_DIR "${CMAKE_CURRENT_BINARY_DIR}/mages-data")
find_package(Python3 REQUIRED COMPONENTS Interpreter)
file(GLOB_RECURSE MAGES_DATA_FILES CONFIGURE_DEPENDS
    "${MAGES_HOST_SOURCE}/profiles/*"
    "${MAGES_HOST_SOURCE}/resources/*"
    "${MAGES_HOST_SOURCE}/src/shaders/*")
if(NOT mages_standalone_apple)
    if(mages_standalone_android)
        set(MAGES_DATA_PACKAGE "${CMAKE_CURRENT_BINARY_DIR}/aether-mages-data.zip")
        set(MAGES_DATA_DIGEST "${CMAKE_CURRENT_BINARY_DIR}/aether-mages-data.sha256")
    else()
        set(MAGES_DATA_PACKAGE "${CMAKE_SOURCE_DIR}/apps/godot_app/mages_runtime/data.zip")
    endif()
    add_custom_command(OUTPUT "${MAGES_DATA_PACKAGE}" ${MAGES_DATA_DIGEST}
        COMMAND "${Python3_EXECUTABLE}" "${CMAKE_SOURCE_DIR}/tools/package_mages_data.py"
            "${MAGES_HOST_SOURCE}" "${MAGES_DATA_PACKAGE}" ${MAGES_DATA_DIGEST}
        DEPENDS ${MAGES_DATA_FILES} "${MAGES_HOST_SOURCE}/gamedefinitions.lua"
            "${CMAKE_SOURCE_DIR}/tools/package_mages_data.py"
        COMMENT "Packing MAGES engine data for export"
        VERBATIM)
endif()
if(mages_standalone_android)
    add_custom_target(aether_mages_stage_data ALL
        DEPENDS "${MAGES_DATA_PACKAGE}" "${MAGES_DATA_DIGEST}")
    install(FILES "${MAGES_DATA_PACKAGE}" "${MAGES_DATA_DIGEST}"
        DESTINATION assets COMPONENT FlutterAndroid)
else()
    add_custom_target(aether_mages_stage_data ALL
        DEPENDS "${MAGES_DATA_PACKAGE}"
        COMMAND "${CMAKE_COMMAND}" -E copy_if_different
            "${MAGES_HOST_SOURCE}/gamedefinitions.lua"
            "${MAGES_DATA_DIR}/gamedefinitions.lua"
        COMMAND "${CMAKE_COMMAND}" -E copy_directory_if_different
            "${MAGES_HOST_SOURCE}/profiles" "${MAGES_DATA_DIR}/profiles"
        COMMAND "${CMAKE_COMMAND}" -E copy_directory_if_different
            "${MAGES_HOST_SOURCE}/resources" "${MAGES_DATA_DIR}/resources"
        COMMAND "${CMAKE_COMMAND}" -E copy_directory_if_different
            "${MAGES_HOST_SOURCE}/src/shaders" "${MAGES_DATA_DIR}/shaders"
        COMMENT "Staging AetherMAGES engine data tree"
        VERBATIM
    )
endif()

if(mages_standalone_apple)
    add_custom_command(TARGET aether_mages_stage_data POST_BUILD
        COMMAND "${CMAKE_COMMAND}" -E copy_if_different
            "${MAGES_HOST_SOURCE}/LICENSE" "${MAGES_HOST_SOURCE}/THIRDPARTY.md"
            "${MAGES_DATA_DIR}"
        VERBATIM)
endif()

add_library(aether_mages_runtime STATIC
    src/mages_runtime_provider.cpp
    src/mages_audio_output.cpp
)

target_compile_features(aether_mages_runtime PUBLIC cxx_std_17)
set_target_properties(aether_mages_runtime PROPERTIES
    POSITION_INDEPENDENT_CODE ON)

target_include_directories(aether_mages_runtime PUBLIC
    "${CMAKE_CURRENT_SOURCE_DIR}/include"
    "${MAGES_HOST_SOURCE}/src/host"
)

if(NOT ((IOS AND mages_standalone_apple) OR mages_standalone_android))
    target_compile_definitions(aether_mages_runtime PRIVATE
        AETHERKIRI_MAGES_DATA_DIR="${MAGES_DATA_DIR}")
endif()
if(mages_standalone_android)
    target_compile_definitions(aether_mages_runtime PRIVATE AETHER_MAGES_STANDALONE_GLES=1)
    target_link_libraries(aether_mages_runtime PRIVATE aether_mages_gles)
endif()

# The provider only calls the stable C ABI of the host library built above.
target_link_libraries(aether_mages_runtime PUBLIC
    engine_api
    impacto
)
add_dependencies(aether_mages_runtime aether_mages_stage_data)
if(mages_standalone_apple)
    target_sources(aether_mages_runtime PRIVATE src/mages_standalone_apple.mm)
    target_compile_definitions(aether_mages_runtime PRIVATE AETHER_MAGES_STANDALONE_METAL=1)
    target_link_libraries(aether_mages_runtime PRIVATE aether_mages_metal)
    set_target_properties(aether_mages_runtime PROPERTIES OBJCXX_STANDARD 17 OBJCXX_STANDARD_REQUIRED ON)
    set_source_files_properties(src/mages_standalone_apple.mm PROPERTIES COMPILE_OPTIONS -fobjc-arc)
endif()

# On macOS, impacto is built as a separate SHARED library. Stage it into the
# Godot export bin directory (same location as aether_kiri_godot.dylib) so
# the extension can load it at runtime via @rpath.
if(APPLE AND NOT IOS AND NOT mages_standalone_apple)
    add_custom_command(TARGET aether_mages_runtime POST_BUILD
        COMMAND ${CMAKE_COMMAND} -E make_directory
            "${CMAKE_SOURCE_DIR}/apps/godot_app/bin/macos/$<LOWER_CASE:$<CONFIG>>"
        COMMAND ${CMAKE_COMMAND} -E copy_if_different
            "$<TARGET_FILE:impacto>"
            "${CMAKE_SOURCE_DIR}/apps/godot_app/bin/macos/$<LOWER_CASE:$<CONFIG>>/$<TARGET_FILE_NAME:impacto>"
        VERBATIM)
endif()

# Audio PCM consumer: drains the impacto host mixer FIFO into an OpenAL
# stream, the same cross-platform output path the siglus runtime uses.
#
# The default output follower is shared with KiriKiri2, which normally adds
# it. MAGES does not require KiriKiri2, so add it here when KRKR2 is off.
if(NOT TARGET aether_openal_device_follower)
    add_subdirectory("${AETHERKIRI_KRKR_DIR}/core/sound/openal"
        "${CMAKE_BINARY_DIR}/packages/AetherKrkr/core/sound/openal")
endif()
target_link_libraries(aether_mages_runtime PRIVATE
    OpenAL::OpenAL
    # Shared with KiriKiri2: one process-wide default output follower.
    aether_openal_device_follower
)

if(AETHERKIRI_INTERNAL_ENABLED AND COMMAND aetherinternal_extend_mages)
    aetherinternal_extend_mages(aether_mages_runtime)
endif()
