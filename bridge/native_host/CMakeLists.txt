add_library(aether_launch_router STATIC src/launch_router.cpp)
target_compile_features(aether_launch_router PUBLIC cxx_std_17)
target_include_directories(aether_launch_router PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_include_directories(aether_launch_router PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}/../game_detection/src")
target_link_libraries(aether_launch_router PUBLIC aether_game_detection PRIVATE engine_api)

if(NOT BUILD_NATIVE_HOST AND NOT AETHERKIRI_NATIVE_HOST_FOR_GODOT AND NOT TARGET aether_systemnnn_runtime)
    return()
endif()

option(BUILD_NATIVE_HOST_SHARED "Build the standalone native host as a shared library" OFF)
if(BUILD_NATIVE_HOST_SHARED)
    add_library(aether_native_host SHARED src/runtime_session.cpp)
    if(APPLE)
        set_target_properties(aether_native_host PROPERTIES
            BUILD_WITH_INSTALL_RPATH YES
            INSTALL_RPATH "@loader_path")
    endif()
else()
    add_library(aether_native_host STATIC src/runtime_session.cpp)
endif()
target_compile_features(aether_native_host PUBLIC cxx_std_17)
target_include_directories(aether_native_host PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}/include")
target_link_libraries(aether_native_host PUBLIC engine_api aether_launch_router)

function(aether_native_host_use_provider target id)
    if(TARGET ${target})
        target_compile_definitions(aether_native_host PRIVATE "AETHER_NATIVE_HOST_WITH_${id}")
        target_link_libraries(aether_native_host PRIVATE ${target})
    endif()
endfunction()

aether_native_host_use_provider(aether_onscripter_runtime ONSCRIPTER)
aether_native_host_use_provider(aether_system3_runtime SYSTEM3)
aether_native_host_use_provider(aether_xsystem35_runtime XSYSTEM35)
aether_native_host_use_provider(aetherkiri_wa2_runtime WA2)
aether_native_host_use_provider(aether_minori_runtime MINORI)
 aether_native_host_use_provider(aether_n2system_runtime N2SYSTEM)
aether_native_host_use_provider(aether_systemnnn_runtime SYSTEMNNN)

if(AETHERKIRI_BUILD_KRKR_AGENT_HOST)
    if(NOT TARGET aether_krkr2_runtime)
        message(FATAL_ERROR
            "The KiriKiri Agent host requires the AetherKrkr runtime target")
    endif()
    target_compile_definitions(aether_native_host PRIVATE
        AETHER_NATIVE_HOST_WITH_KRKR2)
    target_include_directories(aether_native_host PRIVATE
        "${CMAKE_SOURCE_DIR}/abi/src")
    target_link_libraries(aether_native_host PRIVATE aether_krkr2_runtime)
endif()

if(TARGET aether_systemnnn_runtime AND NOT (IOS OR ANDROID))
    find_package(nlohmann_json CONFIG REQUIRED)
    if(NOT ENABLE_TESTS)
        set(_probe_exclude EXCLUDE_FROM_ALL)
    endif()
    add_executable(systemnnn-native-probe ${_probe_exclude}
        "${CMAKE_CURRENT_SOURCE_DIR}/../../tests/systemnnn_native/probe.cpp")
    target_link_libraries(systemnnn-native-probe PRIVATE aether_native_host nlohmann_json::nlohmann_json)
    if(ENABLE_TESTS)
        add_test(NAME systemnnn-native-routing COMMAND systemnnn-native-probe)
    endif()
endif()
