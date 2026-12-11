cmake_minimum_required(VERSION 3.28)

project(aether_siglus_runtime LANGUAGES CXX)

list(APPEND CMAKE_MODULE_PATH "${CMAKE_CURRENT_SOURCE_DIR}/cmake")
include(BuildSiglusRs)

set(SIGLUS_RS_ROOT "${AETHERKIRI_SIGLUS_DIR}")
if(EXISTS "${SIGLUS_RS_ROOT}/crates/game_launcher/Cargo.toml")
    set(SIGLUS_RUST_CRATE game_launcher)
elseif(EXISTS "${SIGLUS_RS_ROOT}/crates/siglus_scene_vm/Cargo.toml")
    set(SIGLUS_RUST_CRATE siglus_scene_vm)
else()
    message(FATAL_ERROR
        "siglus_rs submodule is unavailable. Run "
        "`git submodule update --init packages/AetherSiglus`.")
endif()

aetherkiri_add_siglus_rs(siglus_scene_vm_rs)
if(NOT siglus_scene_vm_rs_FOUND)
    if(BUILD_FLUTTER_ANDROID_HOST)
        message(FATAL_ERROR "Flutter Android Siglus requires a Rust toolchain for ${ANDROID_ABI}")
    endif()
    # Toolchain or platform mapping unavailable; keep the rest of the build
    # green without the Siglus runtime. godot_extension keys off target
    # existence, so nothing else needs to change.
    return()
endif()

find_package(OpenAL CONFIG REQUIRED)
find_package(libjpeg-turbo CONFIG REQUIRED)

if(APPLE)
    # vcpkg's static OpenAL target exports clang-driver flags. They are either
    # redundant (-pthread) or rejected when CMake uses swiftc as the final link
    # driver for the mixed Swift/C++ Godot extension. BuildSiglusRs.cmake lists
    # the required Apple frameworks as normal CMake link items instead.
    get_target_property(AETHERKIRI_OPENAL_LINK_LIBRARIES
        OpenAL::OpenAL INTERFACE_LINK_LIBRARIES)
    if(AETHERKIRI_OPENAL_LINK_LIBRARIES)
        list(FILTER AETHERKIRI_OPENAL_LINK_LIBRARIES
            EXCLUDE REGEX "pthread|^-Wl,-framework")
        set_property(TARGET OpenAL::OpenAL PROPERTY
            INTERFACE_LINK_LIBRARIES "${AETHERKIRI_OPENAL_LINK_LIBRARIES}")
    endif()
endif()

add_library(aether_siglus_runtime STATIC
    src/siglus_runtime_provider.cpp
    src/siglus_audio_output.cpp
    src/siglus_media.cpp
    src/siglus_jpeg_decoder.cpp
)
if(SIGLUS_RUST_CRATE STREQUAL "game_launcher")
    target_sources(aether_siglus_runtime PRIVATE src/visualarts_runtime_provider.cpp)
    target_compile_definitions(aether_siglus_runtime PUBLIC AETHERKIRI_WITH_VISUALARTS)
endif()
if(APPLE AND (BUILD_GODOT_EXTENSION OR BUILD_NATIVE_HOST))
    enable_language(OBJCXX)
    target_sources(aether_siglus_runtime PRIVATE src/siglus_shared_frame.mm)
    target_include_directories(aether_siglus_runtime PRIVATE "${CMAKE_SOURCE_DIR}/abi/include")
    target_link_libraries(aether_siglus_runtime PRIVATE "-framework CoreVideo" "-framework Metal")
    if(NOT BUILD_GODOT_EXTENSION)
        target_compile_definitions(aether_siglus_runtime PRIVATE AETHER_SIGLUS_STANDALONE_APPLE)
    endif()
else()
    target_sources(aether_siglus_runtime PRIVATE src/siglus_shared_frame.cpp)
endif()
target_compile_features(aether_siglus_runtime PUBLIC cxx_std_17)
set_target_properties(aether_siglus_runtime PROPERTIES
    POSITION_INDEPENDENT_CODE ON)

target_include_directories(aether_siglus_runtime PUBLIC
    "${CMAKE_CURRENT_SOURCE_DIR}/include"
)

# Link the Rust archive behind the embedded provider's C ABI.
target_link_libraries(aether_siglus_runtime PUBLIC
    engine_api
    siglus_scene_vm_rs
)

# Audio PCM consumer: drains the Rust kira mixer FIFO into an OpenAL stream.
# This is the same cross-platform output path the embedded Artemis runtime
# uses (OpenAL Soft on iOS/Android/desktop), which avoids owning a second
# SDL audio consumer alongside the krkrsdl3/ONS hosts.
#
# The default output follower is shared with KiriKiri2, which normally adds
# it. Siglus does not require KiriKiri2, so add it here when KRKR2 is off.
if(NOT TARGET aether_openal_device_follower)
    if(NOT EXISTS "${AETHERKIRI_KRKR_DIR}/core/sound/openal/CMakeLists.txt")
        message(FATAL_ERROR "Siglus audio requires the OpenAL follower in packages/AetherKrkr")
    endif()
    add_subdirectory("${AETHERKIRI_KRKR_DIR}/core/sound/openal"
        "${CMAKE_BINARY_DIR}/packages/AetherKrkr/core/sound/openal")
endif()
target_link_libraries(aether_siglus_runtime PRIVATE
    OpenAL::OpenAL
    # Shared with KiriKiri2: one process-wide default output follower.
    aether_openal_device_follower
    $<IF:$<TARGET_EXISTS:libjpeg-turbo::turbojpeg>,libjpeg-turbo::turbojpeg,libjpeg-turbo::turbojpeg-static>
)

if(AETHERKIRI_INTERNAL_ENABLED AND COMMAND aetherinternal_extend_siglus)
    aetherinternal_extend_siglus(aether_siglus_runtime)
endif()

if(AETHERKIRI_INTERNAL_ENABLED AND TARGET aetherinternal_virtual_box)
    target_sources(aether_siglus_runtime PRIVATE src/siglus_localized_images.cpp)
    target_link_libraries(aether_siglus_runtime PRIVATE aetherinternal_virtual_box)
    target_compile_definitions(aether_siglus_runtime PRIVATE AETHERKIRI_SIGLUS_PACKED_IMAGES=1)
endif()
