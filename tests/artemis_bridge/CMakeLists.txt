cmake_minimum_required(VERSION 3.28)
project(ArtemisBridgeContract LANGUAGES C CXX)

enable_testing()
find_package(Catch2 3 CONFIG REQUIRED)
get_filename_component(root "${CMAKE_CURRENT_LIST_DIR}/../.." ABSOLUTE)
set(AETHERKIRI_ARTEMIS_DIR "${root}/packages/AetherArtemis" CACHE PATH "Artemis checkout")
set(AETHERARTEMIS_BUILD_TESTS OFF)
add_subdirectory("${AETHERKIRI_ARTEMIS_DIR}" artemis)

# Both providers see the same ABI headers. Only the second host offers
# a GPU bridge. Neither host links KiriKiri or inherits its include paths.
foreach(mode IN ITEMS cpu gpu)
    set(target "artemis-bridge-${mode}")
    add_executable(${target} registration.cpp)
    if(mode STREQUAL "gpu")
        add_library(aether_krkr2_gpu_bridge INTERFACE)
        target_include_directories(aether_krkr2_gpu_bridge INTERFACE "${root}/abi/include")
        target_compile_definitions(${target} PRIVATE EXPECT_GPU_BRIDGE=1)
    endif()
    aetherartemis_extend_krkr2_runtime(${target} PUBLIC_ROOT "${root}")
    target_link_libraries(${target} PRIVATE Catch2::Catch2WithMain)
    add_test(NAME ${target} COMMAND ${target})
endforeach()
