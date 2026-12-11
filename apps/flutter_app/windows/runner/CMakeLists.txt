cmake_minimum_required(VERSION 3.14)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME} WIN32
  "flutter_window.cpp"
  "main.cpp"
  "runtime_player.cpp"
  "utils.cpp"
  "win32_window.cpp"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
  "Runner.rc"
  "runner.exe.manifest"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# Add preprocessor definitions for the build version.
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION=\"${FLUTTER_VERSION}\"")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MAJOR=${FLUTTER_VERSION_MAJOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_MINOR=${FLUTTER_VERSION_MINOR}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_PATCH=${FLUTTER_VERSION_PATCH}")
target_compile_definitions(${BINARY_NAME} PRIVATE "FLUTTER_VERSION_BUILD=${FLUTTER_VERSION_BUILD}")

# Disable Windows macros that collide with C++ standard library functions.
target_compile_definitions(${BINARY_NAME} PRIVATE "NOMINMAX")

# Add dependency libraries and include directories. Add any application-specific
# dependencies here.
target_compile_options(${BINARY_NAME} PRIVATE /utf-8)
target_link_libraries(${BINARY_NAME} PRIVATE
  flutter flutter_wrapper_app flutter_wrapper_plugin dwmapi ole32 shell32 uuid
  "${AETHER_WINDOWS_NATIVE_BUILD}/bridge/native_host/${AETHER_WINDOWS_NATIVE_CONFIG}/aether_native_host.lib"
  "${AETHER_WINDOWS_NATIVE_BUILD}/bridge/native_host/${AETHER_WINDOWS_NATIVE_CONFIG}/aether_launch_router.lib"
  "${AETHER_WINDOWS_NATIVE_BUILD}/bridge/game_detection/${AETHER_WINDOWS_NATIVE_CONFIG}/aether_game_detection.lib"
  "${AETHER_WINDOWS_NATIVE_BUILD}/abi/${AETHER_WINDOWS_NATIVE_CONFIG}/engine_api.lib"
)
target_include_directories(${BINARY_NAME} PRIVATE
  "${CMAKE_SOURCE_DIR}"
  "${AETHER_REPO_ROOT}/abi/include"
  "${AETHER_REPO_ROOT}/bridge/game_detection/include"
  "${AETHER_REPO_ROOT}/bridge/native_host/include"
)

# Run the Flutter tool portions of the build. This must not be removed.
add_dependencies(${BINARY_NAME} flutter_assemble)
