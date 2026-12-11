cmake_minimum_required(VERSION 3.28)

if(CMAKE_SOURCE_DIR STREQUAL CMAKE_CURRENT_SOURCE_DIR)
    project(AetherMagesMetal LANGUAGES CXX OBJCXX)
    set(AETHERKIRI_MAGES_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../../packages/AetherMAGES"
        CACHE PATH "Path to the pinned AetherMAGES checkout")
    enable_testing()
endif()

enable_language(OBJCXX)

find_package(Python3 REQUIRED COMPONENTS Interpreter)
find_program(AETHER_MAGES_GLSLANG NAMES glslang glslangValidator
    HINTS "${VCPKG_INSTALLED_DIR}/${VCPKG_HOST_TRIPLET}/tools/glslang"
          "${VCPKG_INSTALLED_DIR}/${VCPKG_TARGET_TRIPLET}/tools/glslang" REQUIRED)
find_program(AETHER_MAGES_SPIRV_CROSS NAMES spirv-cross
    HINTS "${VCPKG_INSTALLED_DIR}/${VCPKG_HOST_TRIPLET}/tools/spirv-cross"
          "${VCPKG_INSTALLED_DIR}/${VCPKG_TARGET_TRIPLET}/tools/spirv-cross" REQUIRED)
find_library(AETHER_MAGES_METAL Metal REQUIRED)
find_library(AETHER_MAGES_FOUNDATION Foundation REQUIRED)

set(shader_sources "${AETHERKIRI_MAGES_DIR}/src/shaders/opengl")
set(shader_generator "${AETHERKIRI_MAGES_DIR}/tools/host_shaders.py")
set(generated "${CMAKE_CURRENT_BINARY_DIR}/generated")
set(minimum_version "${CMAKE_OSX_DEPLOYMENT_TARGET}")
if(IOS)
    if(CMAKE_OSX_SYSROOT MATCHES "[Ii][Pp]hone[Ss]imulator")
        set(metal_sdk iphonesimulator)
        set(version_flag -mios-simulator-version-min)
    else()
        set(metal_sdk iphoneos)
        set(version_flag -mios-version-min)
    endif()
    if(NOT minimum_version)
        set(minimum_version 16.0)
    endif()
elseif(CMAKE_SYSTEM_NAME STREQUAL "Darwin")
    set(metal_sdk macosx)
    set(version_flag -mmacosx-version-min)
    if(NOT minimum_version)
        set(minimum_version 13.0)
    endif()
else()
    message(FATAL_ERROR "The MAGES Metal renderer targets macOS and iOS")
endif()
file(GLOB shaders CONFIGURE_DEPENDS "${shader_sources}/*.glsl")
add_custom_command(OUTPUT "${generated}/host_shaders.h" "${generated}/metal_shaders.inc"
    COMMAND "${CMAKE_COMMAND}" -E make_directory "${generated}"
    COMMAND "${Python3_EXECUTABLE}" "${shader_generator}" "${shader_sources}" "${generated}/host_shaders.h"
    COMMAND "${Python3_EXECUTABLE}" "${CMAKE_CURRENT_SOURCE_DIR}/compile_shaders.py"
        "${generated}" "${AETHER_MAGES_GLSLANG}" "${AETHER_MAGES_SPIRV_CROSS}"
        "${metal_sdk}" "${version_flag}=${minimum_version}"
    DEPENDS ${shaders} "${shader_generator}" "${CMAKE_CURRENT_SOURCE_DIR}/compile_shaders.py"
        "${AETHER_MAGES_GLSLANG}" "${AETHER_MAGES_SPIRV_CROSS}"
    COMMENT "Building Metal libraries from the pinned MAGES shader sources"
    VERBATIM)

add_library(aether_mages_metal STATIC metal_gpu.mm "${generated}/metal_shaders.inc")
set_target_properties(aether_mages_metal PROPERTIES
    POSITION_INDEPENDENT_CODE ON OBJCXX_STANDARD 17 OBJCXX_STANDARD_REQUIRED ON)
target_include_directories(aether_mages_metal PUBLIC
    "${CMAKE_CURRENT_SOURCE_DIR}/../include" "${AETHERKIRI_MAGES_DIR}/src/host"
    PRIVATE "${generated}")
target_compile_options(aether_mages_metal PRIVATE -fobjc-arc)
target_link_libraries(aether_mages_metal PRIVATE "${AETHER_MAGES_METAL}" "${AETHER_MAGES_FOUNDATION}")

if(CMAKE_SOURCE_DIR STREQUAL CMAKE_CURRENT_SOURCE_DIR OR ENABLE_TESTS)
    add_executable(mages-metal-gpu-test
        "${CMAKE_CURRENT_SOURCE_DIR}/../../../tests/unit-tests/mages_runtime/metal_gpu.cpp"
        "${generated}/host_shaders.h")
    target_compile_features(mages-metal-gpu-test PRIVATE cxx_std_17)
    target_include_directories(mages-metal-gpu-test PRIVATE "${generated}")
    target_link_libraries(mages-metal-gpu-test PRIVATE aether_mages_metal)
    add_test(NAME mages-metal-gpu COMMAND mages-metal-gpu-test)
endif()
