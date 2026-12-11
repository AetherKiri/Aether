# Project-level configuration.
cmake_minimum_required(VERSION 3.13)
project(runner LANGUAGES CXX)

# The name of the executable created for the application. Change this to change
# the on-disk name of your application.
set(BINARY_NAME "aether_player")
# The unique GTK application identifier for this application. See:
# https://wiki.gnome.org/HowDoI/ChooseApplicationID
set(APPLICATION_ID "org.github.krkr2.aether_player")

# Explicitly opt in to modern CMake behaviors to avoid warnings with recent
# versions of CMake.
cmake_policy(SET CMP0063 NEW)

# Load bundled libraries from the lib/ directory relative to the binary.
set(CMAKE_INSTALL_RPATH "$ORIGIN/lib")

# Root filesystem for cross-building.
if(FLUTTER_TARGET_PLATFORM_SYSROOT)
  set(CMAKE_SYSROOT ${FLUTTER_TARGET_PLATFORM_SYSROOT})
  set(CMAKE_FIND_ROOT_PATH ${CMAKE_SYSROOT})
  set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
  set(CMAKE_FIND_ROOT_PATH_MODE_PACKAGE ONLY)
  set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
  set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
endif()

# Define build configuration options.
if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
  set(CMAKE_BUILD_TYPE "Debug" CACHE
    STRING "Flutter build mode" FORCE)
  set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS
    "Debug" "Profile" "Release")
endif()

# Compilation settings that should be applied to most targets.
#
# Be cautious about adding new options here, as plugins use this function by
# default. In most cases, you should add new options to specific targets instead
# of modifying this function.
function(APPLY_STANDARD_SETTINGS TARGET)
  target_compile_features(${TARGET} PUBLIC cxx_std_14)
  target_compile_options(${TARGET} PRIVATE -Wall -Werror)
  target_compile_options(${TARGET} PRIVATE "$<$<NOT:$<CONFIG:Debug>>:-O3>")
  target_compile_definitions(${TARGET} PRIVATE "$<$<NOT:$<CONFIG:Debug>>:NDEBUG>")
endfunction()

# Flutter library and tool build rules.
set(FLUTTER_MANAGED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/flutter")
add_subdirectory(${FLUTTER_MANAGED_DIR})

# System-level dependencies.
find_package(PkgConfig REQUIRED)
pkg_check_modules(GTK REQUIRED IMPORTED_TARGET gtk+-3.0 glib-2.0>=2.66)
find_package(Threads REQUIRED)
find_package(nlohmann_json CONFIG REQUIRED)

if(NOT CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|amd64|AMD64)$")
  message(FATAL_ERROR "The Linux Flutter runner targets x86_64.")
endif()
get_filename_component(AETHER_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../../.." ABSOLUTE)
set(AETHER_NATIVE_DIR "${AETHER_ROOT}/out/flutter-native/linux/x64/${CMAKE_BUILD_TYPE}")
set(AETHER_LINUX_KIRIKIRI "$ENV{AETHERKIRI_ENABLE_KRKR2}")
if(AETHER_LINUX_KIRIKIRI)
  string(APPEND AETHER_NATIVE_DIR "-kirikiri")
  set(AETHER_KIRIKIRI_BUNDLE "${AETHER_NATIVE_DIR}/kirikiri-bundle")
  set(AETHER_HOST_LIBRARY "${AETHER_KIRIKIRI_BUNDLE}/lib/libaether_native_host.so")
  set(AETHER_ENGINE_LIBRARY "${AETHER_KIRIKIRI_BUNDLE}/lib/libengine_api.so")
else()
  set(AETHER_HOST_LIBRARY "${AETHER_NATIVE_DIR}/bridge/native_host/libaether_native_host.so")
  set(AETHER_ENGINE_LIBRARY "${AETHER_NATIVE_DIR}/abi/libengine_api.so")
endif()
if(NOT EXISTS "${AETHER_HOST_LIBRARY}" OR NOT EXISTS "${AETHER_ENGINE_LIBRARY}")
  message(FATAL_ERROR "Build the Linux native runtime first with apps/flutter_app/build_linux.sh.")
endif()
set(AETHER_LINUX_SOFTPAL_PACKAGE "")
set(AETHER_SOFTPAL_MANIFEST "${AETHER_NATIVE_DIR}/softpal-runtime-publish.txt")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${AETHER_SOFTPAL_MANIFEST}")
if(EXISTS "${AETHER_SOFTPAL_MANIFEST}")
  file(STRINGS "${AETHER_SOFTPAL_MANIFEST}" AETHER_LINUX_SOFTPAL_PACKAGE LIMIT_COUNT 1)
endif()
if(AETHER_LINUX_SOFTPAL_PACKAGE)
  pkg_check_modules(SOFTPAL_CURL REQUIRED IMPORTED_TARGET libcurl)
endif()
set(AETHER_LINUX_FLASH OFF)
if(EXISTS "${AETHER_NATIVE_DIR}/flash-runtime-publish.txt")
  set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${AETHER_NATIVE_DIR}/flash-runtime-publish.txt")
  file(STRINGS "${AETHER_NATIVE_DIR}/flash-runtime-publish.txt" AETHER_LINUX_FLASH LIMIT_COUNT 1)
endif()
if(AETHER_LINUX_FLASH)
  if(AETHER_LINUX_KIRIKIRI)
    set(AETHER_FLASH_LIBRARY "${AETHER_KIRIKIRI_BUNDLE}/lib/libaether_flash_session.so")
  else()
    set(AETHER_FLASH_LIBRARY "${AETHER_NATIVE_DIR}/bridge/native_host/libaether_flash_session.so")
  endif()
  if(NOT EXISTS "${AETHER_FLASH_LIBRARY}")
    message(FATAL_ERROR "Build the Linux Flash runtime first with AETHERKIRI_ENABLE_FLASH=ON.")
  endif()
  pkg_check_modules(FLASH_AUDIO REQUIRED IMPORTED_TARGET sdl2)
endif()
set(AETHER_ENTISGLS_MANIFEST "${AETHER_NATIVE_DIR}/entisgls-runtime-path.txt")
if(EXISTS "${AETHER_ENTISGLS_MANIFEST}")
  set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${AETHER_ENTISGLS_MANIFEST}")
  file(STRINGS "${AETHER_ENTISGLS_MANIFEST}" AETHER_ENTISGLS_RUNTIME LIMIT_COUNT 1)
  if(AETHER_LINUX_KIRIKIRI AND AETHER_ENTISGLS_RUNTIME)
    get_filename_component(AETHER_ENTISGLS_LIBRARY "${AETHER_ENTISGLS_RUNTIME}" NAME)
    set(AETHER_ENTISGLS_RUNTIME "${AETHER_KIRIKIRI_BUNDLE}/lib/${AETHER_ENTISGLS_LIBRARY}")
  endif()
endif()
set(AETHER_LINUX_RENPY_SDK "")
if(EXISTS "${AETHER_NATIVE_DIR}/renpy-runtime-publish.txt")
  set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${AETHER_NATIVE_DIR}/renpy-runtime-publish.txt")
  file(STRINGS "${AETHER_NATIVE_DIR}/renpy-runtime-publish.txt" AETHER_LINUX_RENPY_SDK LIMIT_COUNT 1)
endif()
if(AETHER_LINUX_RENPY_SDK)
  find_package(X11 REQUIRED)
  add_library(aether_renpy_sdl_hook SHARED "${AETHER_ROOT}/bridge/renpy_runtime/sdl_dynamic_hook.cpp")
  target_link_libraries(aether_renpy_sdl_hook PRIVATE ${CMAKE_DL_LIBS})
  add_executable(aether-renpy-linux
    "${AETHER_ROOT}/bridge/renpy_runtime/linux_player.cpp"
    "${AETHER_ROOT}/bridge/godot_extension/src/renpy_native_linux.cpp")
  target_compile_features(aether-renpy-linux PRIVATE cxx_std_17)
  target_link_libraries(aether-renpy-linux PRIVATE X11::X11 Threads::Threads ${CMAKE_DL_LIBS})
  add_dependencies(aether-renpy-linux aether_renpy_sdl_hook)
endif()

# Application build; see runner/CMakeLists.txt.
add_subdirectory("runner")

# Run the Flutter tool portions of the build. This must not be removed.
add_dependencies(${BINARY_NAME} flutter_assemble)

# Only the install-generated bundle's copy of the executable will launch
# correctly, since the resources must in the right relative locations. To avoid
# people trying to run the unbundled copy, put it in a subdirectory instead of
# the default top-level location.
set_target_properties(${BINARY_NAME}
  PROPERTIES
  RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/intermediates_do_not_run"
)


# Generated plugin build rules, which manage building the plugins and adding
# them to the application.
include(flutter/generated_plugins.cmake)


# === Installation ===
# By default, "installing" just makes a relocatable bundle in the build
# directory.
set(BUILD_BUNDLE_DIR "${PROJECT_BINARY_DIR}/bundle")
if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)
  set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "..." FORCE)
endif()

# Start with a clean build bundle directory every time.
install(CODE "
  file(REMOVE_RECURSE \"${BUILD_BUNDLE_DIR}/\")
  " COMPONENT Runtime)

set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/data")
set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}/lib")

install(TARGETS ${BINARY_NAME} RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  COMPONENT Runtime)

install(FILES "${AETHER_ROOT}/apps/godot_app/assets/fonts/aetherkiri-runtime-cjk.otf"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}" COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}" COMPONENT Runtime)
if(AETHER_LINUX_KIRIKIRI)
  install(DIRECTORY "${AETHER_KIRIKIRI_BUNDLE}/lib/" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}" COMPONENT Runtime)
  install(DIRECTORY "${AETHER_KIRIKIRI_BUNDLE}/licenses/"
    DESTINATION "${CMAKE_INSTALL_PREFIX}/licenses/providers/kirikiri" COMPONENT Runtime)
  install(FILES
    "${AETHER_ROOT}/apps/godot_app/assets/fonts/aetherkiri-runtime-cjk.otf"
    "${AETHER_ROOT}/apps/godot_app/assets/fonts/aetherkiri-runtime-symbols.ttf"
    DESTINATION "${INSTALL_BUNDLE_DATA_DIR}/kirikiri-fonts" COMPONENT Runtime)
else()
  install(FILES "${AETHER_HOST_LIBRARY}" "${AETHER_ENGINE_LIBRARY}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}" COMPONENT Runtime)
endif()

if(AETHER_LINUX_SOFTPAL_PACKAGE)
  set(softpal_notices "${CMAKE_INSTALL_PREFIX}/licenses/providers/softpal")
  install(FILES "${AETHER_LINUX_SOFTPAL_PACKAGE}/aether_runtime/COPYING"
    DESTINATION "${softpal_notices}" RENAME AetherSoftPal.txt COMPONENT Runtime)
  foreach(header IN ITEMS stb_image stb_image_write)
    file(READ "${AETHER_LINUX_SOFTPAL_PACKAGE}/third_party/${header}.h" source)
    string(FIND "${source}" "This software is available under 2 licenses" start)
    if(start LESS 0)
      message(FATAL_ERROR "Could not find the pinned SoftPal ${header} license")
    endif()
    string(SUBSTRING "${source}" ${start} -1 notice)
    string(STRIP "${notice}" notice)
    string(REGEX REPLACE "[*]/$" "" notice "${notice}")
    set(notice_path "${CMAKE_CURRENT_BINARY_DIR}/softpal-${header}.txt")
    file(CONFIGURE OUTPUT "${notice_path}" CONTENT "${notice}\n" @ONLY)
    install(FILES "${notice_path}" DESTINATION "${softpal_notices}"
      RENAME "${header}.txt" COMPONENT Runtime)
  endforeach()
endif()

install(DIRECTORY "${AETHER_NATIVE_DIR}/bridge/native_host/flutter-provider-licenses/rfvp/"
  DESTINATION "${CMAKE_INSTALL_PREFIX}/licenses/providers/rfvp" OPTIONAL COMPONENT Runtime)
if(AETHER_LINUX_FLASH)
  if(NOT AETHER_LINUX_KIRIKIRI)
    install(FILES "${AETHER_FLASH_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}" COMPONENT Runtime)
  endif()
  install(FILES "${AETHER_ROOT}/packages/ruffle/LICENSE.md"
    DESTINATION "${CMAKE_INSTALL_PREFIX}/licenses/providers/ruffle" COMPONENT Runtime)
endif()
if(AETHER_ENTISGLS_RUNTIME)
  if(NOT AETHER_LINUX_KIRIKIRI)
    install(FILES "${AETHER_ENTISGLS_RUNTIME}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}" COMPONENT Runtime)
  endif()
  install(DIRECTORY "${AETHER_NATIVE_DIR}/bridge/native_host/flutter-provider-licenses/entisgls/"
    DESTINATION "${CMAKE_INSTALL_PREFIX}/licenses/providers/entisgls" COMPONENT Runtime)
  install(FILES "${AETHER_ROOT}/apps/godot_app/assets/fonts/aetherkiri-runtime-cjk.otf"
    DESTINATION "${CMAKE_INSTALL_PREFIX}/fonts" RENAME default.otf COMPONENT Runtime)
endif()
if(AETHER_LINUX_RENPY_SDK)
  install(TARGETS aether-renpy-linux aether_renpy_sdl_hook
    RUNTIME DESTINATION "${INSTALL_BUNDLE_LIB_DIR}/renpy" COMPONENT Runtime
    LIBRARY DESTINATION "${INSTALL_BUNDLE_LIB_DIR}/renpy" COMPONENT Runtime)
  install(DIRECTORY "${AETHER_LINUX_RENPY_SDK}/"
    DESTINATION "${CMAKE_INSTALL_PREFIX}/renpy-runtime" COMPONENT Runtime
    USE_SOURCE_PERMISSIONS
    PATTERN "__pycache__" EXCLUDE)
  install(DIRECTORY "${AETHER_ROOT}/apps/godot_app/renpy_runtime/"
    DESTINATION "${INSTALL_BUNDLE_DATA_DIR}/renpy-host" COMPONENT Runtime
    PATTERN "__pycache__" EXCLUDE)
endif()

install(CODE "
  file(REMOVE_RECURSE \"\$ENV{DESTDIR}${CMAKE_INSTALL_PREFIX}/licenses/providers/cmvs\")
  " COMPONENT Runtime)
install(DIRECTORY "${AETHER_NATIVE_DIR}/bridge/native_host/flutter-provider-licenses/cmvs/"
  DESTINATION "${CMAKE_INSTALL_PREFIX}/licenses/providers/cmvs" OPTIONAL COMPONENT Runtime)

set(AETHER_N2SYSTEM_MANIFEST "${AETHER_NATIVE_DIR}/n2system-runtime-publish.txt")
file(STRINGS "${AETHER_N2SYSTEM_MANIFEST}" AETHER_N2SYSTEM_PUBLISH LIMIT_COUNT 1)
if(AETHER_N2SYSTEM_PUBLISH)
  find_package(Python3 REQUIRED COMPONENTS Interpreter)
  install(CODE "
    execute_process(COMMAND \"${Python3_EXECUTABLE}\" \"${AETHER_ROOT}/tools/stage_n2system_runtime.py\"
      --manifest \"${AETHER_N2SYSTEM_MANIFEST}\"
      --destination \"\$ENV{DESTDIR}${INSTALL_BUNDLE_LIB_DIR}/n2system-runtime\"
      COMMAND_ERROR_IS_FATAL ANY)
    " COMPONENT Runtime)
else()
  install(CODE "
    file(REMOVE_RECURSE \"\$ENV{DESTDIR}${INSTALL_BUNDLE_LIB_DIR}/n2system-runtime\")
    " COMPONENT Runtime)
endif()

foreach(bundled_library ${PLUGIN_BUNDLED_LIBRARIES})
  install(FILES "${bundled_library}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endforeach(bundled_library)

# Copy the native assets provided by the build.dart from all packages.
set(NATIVE_ASSETS_DIR "${PROJECT_BUILD_DIR}native_assets/linux/")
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
if(NOT CMAKE_BUILD_TYPE MATCHES "Debug")
  install(FILES "${AOT_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()
