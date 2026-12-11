cmake_minimum_required(VERSION 3.28)

# Use the package hooks queried by the Apple native host's CMake setup.
find_package(AetherInternal CONFIG QUIET NO_DEFAULT_PATH)
set(native_frame_effects OFF)
if(COMMAND aetherinternal_extend_neural_frame_effects OR COMMAND aetherinternal_extend_native_frame_effects)
    set(native_frame_effects ON)
endif()
execute_process(COMMAND "${CMAKE_COMMAND}" -E echo "${native_frame_effects}" COMMAND_ERROR_IS_FATAL ANY)
