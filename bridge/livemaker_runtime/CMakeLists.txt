set(_lm_dir "${AETHERKIRI_LIVEMAKER_DIR}")
set(_lm_project "${_lm_dir}/aether_runtime/AetherLiveMaker.Host.csproj")
if(NOT EXISTS "${_lm_project}")
    message(FATAL_ERROR "Initialize packages/AetherLiveMaker or disable AETHERKIRI_ENABLE_LIVEMAKER")
endif()
find_program(AETHERKIRI_DOTNET_EXECUTABLE dotnet REQUIRED)
find_package(SDL2 CONFIG REQUIRED)
find_package(FFMPEG REQUIRED)

set(_lm_arch "${CMAKE_SYSTEM_PROCESSOR}")
if(APPLE AND CMAKE_OSX_ARCHITECTURES)
    set(_lm_arch "${CMAKE_OSX_ARCHITECTURES}")
endif()
if(_lm_arch MATCHES "^(aarch64|arm64|ARM64)$")
    set(_lm_arch arm64)
elseif(_lm_arch MATCHES "^(x86_64|x64|AMD64|amd64)$")
    set(_lm_arch x64)
else()
    message(FATAL_ERROR "LiveMaker NativeAOT requires a single arm64 or x64 target")
endif()

set(_lm_publish "${CMAKE_CURRENT_BINARY_DIR}/publish")
set(_lm_host "${_lm_publish}/aether_livemaker${CMAKE_SHARED_LIBRARY_SUFFIX}")
set(_lm_properties "")
set(_lm_package "")
set(_lm_env "")
if(ANDROID)
    set(_lm_platform linux-bionic)
    if(NOT ANDROID_ABI STREQUAL "arm64-v8a")
        message(FATAL_ERROR "LiveMaker for Android requires arm64-v8a")
    endif()
    # The legacy NDK toolchain can report CMAKE_SYSTEM_VERSION=1.
    string(REGEX REPLACE "^android-" "" _lm_api "${ANDROID_PLATFORM}")
    if(NOT _lm_api MATCHES "^[0-9]+$" OR _lm_api LESS 21)
        set(_lm_api 24)
    endif()
    get_filename_component(_lm_ndk_bin "${CMAKE_C_COMPILER}" DIRECTORY)
    set(_lm_env "PATH=${_lm_ndk_bin}:$ENV{PATH}")
    list(APPEND _lm_properties -p:PublishAotUsingRuntimePack=true
        "-p:CppCompilerAndLinker=${_lm_ndk_bin}/clang"
        "-p:CppLibCreator=${_lm_ndk_bin}/llvm-ar"
        "-p:AetherAndroidTargetTriple=aarch64-linux-android${_lm_api}")
elseif(IOS)
    set(_lm_platform ios)
    set(_lm_sdk iPhoneOS)
    if(CMAKE_OSX_SYSROOT MATCHES "[Ss]imulator")
        set(_lm_platform iossimulator)
        set(_lm_sdk iPhoneSimulator)
    endif()
    set(_lm_minimum "${CMAKE_OSX_DEPLOYMENT_TARGET}")
    if(NOT _lm_minimum)
        set(_lm_minimum 16.0)
    endif()
    list(APPEND _lm_properties -p:PublishAotUsingRuntimePack=true "-p:AppleMinOSVersion=${_lm_minimum}")
    # A framework keeps the managed runtime independent of any static AOT
    # runtime already linked into the Godot app.
    set(_lm_framework "${_lm_publish}/AetherLiveMaker.framework")
    set(_lm_host "${_lm_framework}/AetherLiveMaker")
    configure_file(Info.plist.in "${CMAKE_CURRENT_BINARY_DIR}/Info.plist" @ONLY)
    set(_lm_package
        COMMAND "${CMAKE_COMMAND}" -E make_directory "${_lm_framework}"
        COMMAND "${CMAKE_COMMAND}" -E copy "${CMAKE_CURRENT_BINARY_DIR}/Info.plist" "${_lm_framework}/Info.plist"
        COMMAND "${CMAKE_COMMAND}" -E copy "${_lm_publish}/aether_livemaker.dylib" "${_lm_host}"
        COMMAND "${CMAKE_INSTALL_NAME_TOOL}" -id "@rpath/AetherLiveMaker.framework/AetherLiveMaker" "${_lm_host}")
elseif(APPLE)
    set(_lm_platform osx)
elseif(WIN32)
    set(_lm_platform win)
elseif(CMAKE_SYSTEM_NAME STREQUAL "Linux")
    set(_lm_platform linux)
else()
    message(FATAL_ERROR "Unsupported LiveMaker target: ${CMAKE_SYSTEM_NAME}")
endif()
if(ANDROID OR _lm_platform STREQUAL "linux")
    set(_lm_host "${_lm_publish}/libaether_livemaker.so")
    set(_lm_package COMMAND "${CMAKE_COMMAND}" -E copy "${_lm_publish}/aether_livemaker.so" "${_lm_host}")
endif()

file(GLOB_RECURSE _lm_sources CONFIGURE_DEPENDS "${_lm_dir}/src/*.cs" "${_lm_dir}/src/*.csproj"
    "${_lm_dir}/aether_runtime/*.cs" "${_lm_dir}/aether_runtime/*.csproj")
list(FILTER _lm_sources EXCLUDE REGEX "/(bin|obj)/")
set(_lm_font "${CMAKE_SOURCE_DIR}/apps/godot_app/assets/fonts/aetherkiri-runtime-cjk.otf")
set(_lm_rid "${_lm_platform}-${_lm_arch}")
add_custom_command(OUTPUT "${_lm_host}"
    COMMAND "${CMAKE_COMMAND}" -E env ${_lm_env} "${AETHERKIRI_DOTNET_EXECUTABLE}" publish "${_lm_project}"
        -c Release -r "${_lm_rid}" -o "${_lm_publish}" --artifacts-path "${CMAKE_CURRENT_BINARY_DIR}/artifacts"
        "-p:AetherFont=${_lm_font}" ${_lm_properties}
    ${_lm_package}
    DEPENDS ${_lm_sources} "${_lm_font}" "${_lm_dir}/Directory.Build.props"
        "${_lm_dir}/Directory.Build.targets" "${_lm_dir}/Directory.Packages.props" Info.plist.in
    COMMENT "Publishing LiveMaker NativeAOT host (${_lm_rid})"
    VERBATIM)
add_custom_target(aether_livemaker_publish DEPENDS "${_lm_host}")
add_library(aether_livemaker_host SHARED IMPORTED GLOBAL)
set_target_properties(aether_livemaker_host PROPERTIES IMPORTED_LOCATION "${_lm_host}")
add_dependencies(aether_livemaker_host aether_livemaker_publish)
if(IOS)
    set_property(TARGET aether_livemaker_host PROPERTY AETHER_LIVEMAKER_FRAMEWORK "${_lm_framework}")
endif()

# Reference only symbols used by the managed decoder, including those hidden
# in static vcpkg builds. The managed resolver never opens a host system codec.
file(GLOB _lm_decoders CONFIGURE_DEPENDS "${_lm_dir}/src/LiveMaker.Media/Video/*.cs")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS ${_lm_decoders})
set(_lm_symbols "")
foreach(_file IN LISTS _lm_decoders)
    file(READ "${_file}" _source)
    string(REGEX MATCHALL "ffmpeg[.](av|swr|sws)[a-zA-Z0-9_]+[(]" _calls "${_source}")
    foreach(_call IN LISTS _calls)
        string(REGEX REPLACE "^ffmpeg[.]|[(]$" "" _name "${_call}")
        list(APPEND _lm_symbols "${_name}")
    endforeach()
endforeach()
list(REMOVE_DUPLICATES _lm_symbols)
list(JOIN _lm_symbols ")\nLM_SYMBOL(" _lm_symbols)
file(GENERATE OUTPUT "${CMAKE_CURRENT_BINARY_DIR}/livemaker_media_symbols.inc" CONTENT "LM_SYMBOL(${_lm_symbols})\n")

add_library(aether_livemaker_runtime STATIC src/provider.cpp src/media.cpp)
add_dependencies(aether_livemaker_runtime aether_livemaker_publish)
target_compile_features(aether_livemaker_runtime PRIVATE cxx_std_17)
set_target_properties(aether_livemaker_runtime PROPERTIES POSITION_INDEPENDENT_CODE ON)
target_include_directories(aether_livemaker_runtime PUBLIC include
    PRIVATE "${_lm_dir}/aether_runtime/include" "${CMAKE_CURRENT_BINARY_DIR}" ${FFMPEG_INCLUDE_DIRS})
target_link_libraries(aether_livemaker_runtime PUBLIC engine_api PRIVATE aether_game_detection
    $<IF:$<TARGET_EXISTS:SDL2::SDL2>,SDL2::SDL2,SDL2::SDL2-static> ${FFMPEG_LIBRARIES} ${CMAKE_DL_LIBS})
if(APPLE OR ANDROID)
    find_package(Iconv REQUIRED)
    target_link_libraries(aether_livemaker_runtime PRIVATE Iconv::Iconv)
endif()
if(ANDROID)
    find_package(OpenSSL REQUIRED)
    target_link_libraries(aether_livemaker_runtime PRIVATE OpenSSL::Crypto)
endif()
if(IOS)
    target_compile_definitions(aether_livemaker_runtime PRIVATE AETHER_LIVEMAKER_IOS=1)
endif()
