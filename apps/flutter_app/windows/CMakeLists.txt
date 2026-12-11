# Project-level configuration.
cmake_minimum_required(VERSION 3.14)
project(aether_player LANGUAGES CXX)

if(NOT CMAKE_VS_PLATFORM_NAME STREQUAL "x64")
  message(FATAL_ERROR "The Aether Flutter Windows preview requires the Visual Studio x64 target.")
endif()

# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
set(BINARY_NAME "aether_player")

# Explicitly opt in to modern CMake behaviors to avoid warnings with recent
# versions of CMake.
cmake_policy(VERSION 3.14...3.25)

# Define build configuration option.
get_property(IS_MULTICONFIG GLOBAL PROPERTY GENERATOR_IS_MULTI_CONFIG)
if(IS_MULTICONFIG)
  set(CMAKE_CONFIGURATION_TYPES "Debug;Profile;Release"
    CACHE STRING "" FORCE)
else()
  if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
    set(CMAKE_BUILD_TYPE "Debug" CACHE
      STRING "Flutter build mode" FORCE)
    set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS
      "Debug" "Profile" "Release")
  endif()
endif()
# Define settings for the Profile build mode.
set(CMAKE_EXE_LINKER_FLAGS_PROFILE "${CMAKE_EXE_LINKER_FLAGS_RELEASE}")
set(CMAKE_SHARED_LINKER_FLAGS_PROFILE "${CMAKE_SHARED_LINKER_FLAGS_RELEASE}")
set(CMAKE_C_FLAGS_PROFILE "${CMAKE_C_FLAGS_RELEASE}")
set(CMAKE_CXX_FLAGS_PROFILE "${CMAKE_CXX_FLAGS_RELEASE}")

# Use Unicode for all projects.
add_definitions(-DUNICODE -D_UNICODE)

# Compilation settings that should be applied to most targets.
#
# Be cautious about adding new options here, as plugins use this function by
# default. In most cases, you should add new options to specific targets instead
# of modifying this function.
function(APPLY_STANDARD_SETTINGS TARGET)
  target_compile_features(${TARGET} PUBLIC cxx_std_17)
  target_compile_options(${TARGET} PRIVATE /W4 /WX /wd"4100")
  target_compile_options(${TARGET} PRIVATE /EHsc)
  target_compile_definitions(${TARGET} PRIVATE "$<$<CONFIG:Debug>:_DEBUG>")
endfunction()

# Flutter library and tool build rules.
set(FLUTTER_MANAGED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/flutter")
add_subdirectory(${FLUTTER_MANAGED_DIR})

# Resolve per-configuration libraries produced by build_windows.ps1.
get_filename_component(AETHER_REPO_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../../.." ABSOLUTE)
set(AETHER_WINDOWS_NATIVE_BUILD "${AETHER_REPO_ROOT}/out/flutter-native/windows/x64")
set(AETHER_WINDOWS_NATIVE_CONFIG "$<IF:$<CONFIG:Debug>,Debug,Release>")
set(AETHER_WINDOWS_NATIVE_DLLS
  "${AETHER_WINDOWS_NATIVE_BUILD}/bridge/native_host/${AETHER_WINDOWS_NATIVE_CONFIG}/aether_native_host.dll"
  "${AETHER_WINDOWS_NATIVE_BUILD}/abi/${AETHER_WINDOWS_NATIVE_CONFIG}/engine_api.dll"
)

# Application build; see runner/CMakeLists.txt.
add_subdirectory("runner")


# Generated plugin build rules, which manage building the plugins and adding
# them to the application.
include(flutter/generated_plugins.cmake)


# === Installation ===
# Support files are copied into place next to the executable, so that it can
# run in place. This is done instead of making a separate bundle (as on Linux)
# so that building and running from within Visual Studio will work.
set(BUILD_BUNDLE_DIR "$<TARGET_FILE_DIR:${BINARY_NAME}>")
# Make the "install" step default, as it's required to run.
set(CMAKE_VS_INCLUDE_INSTALL_TO_DEFAULT_BUILD 1)
if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)
  set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "..." FORCE)
endif()

set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/data")
set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}")
set(INSTALL_BUNDLE_LICENSES_DIR "${CMAKE_INSTALL_PREFIX}/licenses")

install(TARGETS ${BINARY_NAME} RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

install(FILES ${AETHER_WINDOWS_NATIVE_DLLS}
  DESTINATION "${INSTALL_BUNDLE_LIB_DIR}" COMPONENT Runtime)
set(N2SYSTEM_BUNDLE_DIR "${INSTALL_BUNDLE_LIB_DIR}/n2system-runtime")
install(CODE "file(REMOVE_RECURSE \"${N2SYSTEM_BUNDLE_DIR}\")" COMPONENT Runtime)
install(DIRECTORY
  "${AETHER_WINDOWS_NATIVE_BUILD}/bridge/native_host/${AETHER_WINDOWS_NATIVE_CONFIG}/n2system-runtime/"
  DESTINATION "${N2SYSTEM_BUNDLE_DIR}" OPTIONAL COMPONENT Runtime
  PATTERN "*.pdb" EXCLUDE
  PATTERN "nativeaot.stamp" EXCLUDE)
install(FILES "${AETHER_REPO_ROOT}/apps/godot_app/assets/fonts/aetherkiri-runtime-cjk.otf"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}" COMPONENT Runtime)
install(FILES "${AETHER_REPO_ROOT}/apps/godot_app/assets/fonts/OFL.txt"
  DESTINATION "${INSTALL_BUNDLE_LICENSES_DIR}/fonts"
  RENAME "NotoSansCJK-OFL.txt" COMPONENT Runtime)
install(FILES "${AETHER_REPO_ROOT}/apps/godot_app/assets/fonts/Figtree-OFL.txt"
  DESTINATION "${INSTALL_BUNDLE_LICENSES_DIR}/fonts" COMPONENT Runtime)

# Static libraries linked by the Windows host and its header-only JSON dependency.
set(AETHER_WINDOWS_VCPKG_SHARE
  "${AETHER_WINDOWS_NATIVE_BUILD}/vcpkg_installed/x64-windows-static-md/share")
set(AETHER_WINDOWS_RUNTIME_PORTS
  brotli bzip2 fmt freetype harfbuzz libiconv libjpeg-turbo libogg libpng
  libvorbis libwebp lua mpg123 nlohmann-json sdl2 sdl2-image sdl2-mixer
  sdl2-ttf spdlog wavpack zlib)
foreach(port IN LISTS AETHER_WINDOWS_RUNTIME_PORTS)
  install(FILES "${AETHER_WINDOWS_VCPKG_SHARE}/${port}/copyright"
    DESTINATION "${INSTALL_BUNDLE_LICENSES_DIR}/vcpkg"
    RENAME "${port}.txt" COMPONENT Runtime)
endforeach()

foreach(provider IN ITEMS system3 xsystem35 rfvp)
  set(provider_licenses "${INSTALL_BUNDLE_LICENSES_DIR}/providers/${provider}")
  install(CODE "file(REMOVE_RECURSE \"${provider_licenses}\")" COMPONENT Runtime)
  install(DIRECTORY
    "${AETHER_WINDOWS_NATIVE_BUILD}/bridge/native_host/${AETHER_WINDOWS_NATIVE_CONFIG}/flutter-provider-licenses/${provider}/"
    DESTINATION "${provider_licenses}" OPTIONAL COMPONENT Runtime)
endforeach()

if(PLUGIN_BUNDLED_LIBRARIES)
  install(FILES "${PLUGIN_BUNDLED_LIBRARIES}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()

# Copy the native assets provided by the build.dart from all packages.
set(NATIVE_ASSETS_DIR "${PROJECT_BUILD_DIR}native_assets/windows/")
install(DIRECTORY "${NATIVE_ASSETS_DIR}"
   DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
   COMPONENT Runtime)

# Fully re-copy the assets directory on each build to avoid having stale files
# from a previous install.
set(FLUTTER_ASSET_DIR_NAME "flutter_assets")
install(CODE "
  file(REMOVE_RECURSE \"${INSTALL_BUNDLE_DATA_DIR}/${FLUTTER_ASSET_DIR_NAME}\")
  " COMPONENT Runtime)
install(DIRECTORY "${PROJECT_BUILD_DIR}/${FLUTTER_ASSET_DIR_NAME}"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}" COMPONENT Runtime)

# Install the AOT library on non-Debug builds only.
install(FILES "${AOT_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  CONFIGURATIONS Profile;Release
  COMPONENT Runtime)
