find_package(Python3 REQUIRED COMPONENTS Interpreter)
set(impacto_shaders "${AETHERKIRI_MAGES_DIR}/src/shaders/opengl")
set(impacto_compiler "${AETHERKIRI_MAGES_DIR}/tools/host_shaders.py")
file(GLOB shaders CONFIGURE_DEPENDS "${impacto_shaders}/*.glsl")
set(host_header "${CMAKE_CURRENT_BINARY_DIR}/host_shaders.h")
set(gles_header "${CMAKE_CURRENT_BINARY_DIR}/gles_shaders.inc")
add_custom_command(OUTPUT "${host_header}" "${gles_header}"
    COMMAND "${Python3_EXECUTABLE}" "${impacto_compiler}" "${impacto_shaders}" "${host_header}"
    COMMAND "${Python3_EXECUTABLE}" "${CMAKE_CURRENT_SOURCE_DIR}/compile_shaders.py"
        "${host_header}" "${gles_header}"
    DEPENDS "${impacto_compiler}" "${CMAKE_CURRENT_SOURCE_DIR}/compile_shaders.py" ${shaders}
    VERBATIM)

add_library(aether_mages_gles STATIC gles_gpu.cpp "${host_header}" "${gles_header}")
set_target_properties(aether_mages_gles PROPERTIES POSITION_INDEPENDENT_CODE ON)
target_compile_features(aether_mages_gles PRIVATE cxx_std_17)
target_include_directories(aether_mages_gles PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}"
    "${AETHERKIRI_MAGES_DIR}/src/host" PRIVATE "${CMAKE_CURRENT_BINARY_DIR}")
target_link_libraries(aether_mages_gles PRIVATE EGL GLESv3 log)
