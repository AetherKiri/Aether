cmake_minimum_required(VERSION 3.13)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME}
  "main.cc"
  "my_application.cc"
  "runtime_player.cc"
  "flash_catalog.cc"
  "flash_library.cc"
  "${FLUTTER_MANAGED_DIR}/generated_plugin_registrant.cc"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# Add preprocessor definitions for the application ID.
add_definitions(-DAPPLICATION_ID="${APPLICATION_ID}")

# Add dependency libraries. Add any application-specific dependencies here.
target_link_libraries(${BINARY_NAME} PRIVATE flutter)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::GTK)

target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}")

target_compile_features(${BINARY_NAME} PRIVATE cxx_std_17)
target_include_directories(${BINARY_NAME} PRIVATE
  "${AETHER_ROOT}/abi/include"
  "${AETHER_ROOT}/bridge/game_detection/include"
  "${AETHER_ROOT}/bridge/native_host/include")
target_link_libraries(${BINARY_NAME} PRIVATE "${AETHER_HOST_LIBRARY}" "${AETHER_ENGINE_LIBRARY}"
  Threads::Threads nlohmann_json::nlohmann_json)
if(AETHER_LINUX_FLASH)
  target_compile_definitions(${BINARY_NAME} PRIVATE AETHER_FLUTTER_LINUX_FLASH)
  target_link_libraries(${BINARY_NAME} PRIVATE "${AETHER_FLASH_LIBRARY}" PkgConfig::FLASH_AUDIO)
endif()
if(AETHER_ENTISGLS_RUNTIME)
  # The provider is beside the host only after installation. Resolve its
  # dependency while linking the runner as well.
  find_package(OpenGL REQUIRED COMPONENTS EGL GLX)
  target_compile_definitions(${BINARY_NAME} PRIVATE AETHER_FLUTTER_LINUX_ENTISGLS)
  target_link_libraries(${BINARY_NAME} PRIVATE "${AETHER_ENTISGLS_RUNTIME}" OpenGL::EGL OpenGL::GLX)
endif()
if(AETHER_LINUX_SOFTPAL_PACKAGE)
  target_compile_definitions(${BINARY_NAME} PRIVATE AETHER_FLUTTER_LINUX_SOFTPAL)
  target_sources(${BINARY_NAME} PRIVATE "softpal_http.cc")
  target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::SOFTPAL_CURL)
endif()
if(AETHER_LINUX_RENPY_SDK)
  target_compile_definitions(${BINARY_NAME} PRIVATE AETHER_FLUTTER_LINUX_RENPY)
  target_sources(${BINARY_NAME} PRIVATE "renpy_player.cc")
  target_link_libraries(${BINARY_NAME} PRIVATE X11::X11 nlohmann_json::nlohmann_json)
endif()
