add_library(aether_flutter_android SHARED runtime_jni.cpp)
target_compile_features(aether_flutter_android PRIVATE cxx_std_17)
target_link_libraries(aether_flutter_android PRIVATE aether_native_host android)
find_package(nlohmann_json CONFIG REQUIRED)
target_link_libraries(aether_flutter_android PRIVATE nlohmann_json::nlohmann_json)
set_target_properties(aether_flutter_android PROPERTIES
    CXX_VISIBILITY_PRESET hidden
    VISIBILITY_INLINES_HIDDEN YES)

install(TARGETS aether_flutter_android aether_native_host engine_api
    LIBRARY DESTINATION "${ANDROID_ABI}" COMPONENT FlutterAndroid)
if(TARGET aether_onscripter_runtime OR TARGET aether_system3_runtime OR TARGET aether_xsystem35_runtime)
    find_package(SDL2 CONFIG REQUIRED)
    if(TARGET SDL2::SDL2)
        install(FILES "$<TARGET_FILE:SDL2::SDL2>"
            DESTINATION "${ANDROID_ABI}" COMPONENT FlutterAndroid)
    endif()
endif()

if(NOT ANDROID_STL STREQUAL "c++_shared")
    message(FATAL_ERROR "The Flutter Android host requires ANDROID_STL=c++_shared")
endif()
if(ANDROID_ABI STREQUAL "arm64-v8a")
    set(_android_arch aarch64-linux-android)
elseif(ANDROID_ABI STREQUAL "x86_64")
    set(_android_arch x86_64-linux-android)
else()
    message(FATAL_ERROR "Unsupported Flutter Android ABI: ${ANDROID_ABI}")
endif()
file(GLOB _android_stl "$ENV{ANDROID_NDK_HOME}/toolchains/llvm/prebuilt/*/sysroot/usr/lib/${_android_arch}/libc++_shared.so")
if(NOT _android_stl)
    message(FATAL_ERROR "Could not find libc++_shared.so for ${ANDROID_ABI} in the selected NDK")
endif()
install(FILES ${_android_stl} DESTINATION "${ANDROID_ABI}" COMPONENT FlutterAndroid)
