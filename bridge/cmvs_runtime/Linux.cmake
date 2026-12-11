find_package(Python3 REQUIRED COMPONENTS Interpreter)

get_target_property(cmvs_archive cmvs_host IMPORTED_LOCATION)
get_filename_component(cmvs_release_dir "${cmvs_archive}" DIRECTORY)
get_filename_component(cmvs_platform_dir "${cmvs_release_dir}" DIRECTORY)
get_filename_component(cmvs_target "${cmvs_platform_dir}" NAME)
get_filename_component(cmvs_cargo_dir "${cmvs_platform_dir}" DIRECTORY)

set(cmvs_source "${CMAKE_SOURCE_DIR}/packages/AetherCMVS")
set(cmvs_notices "${CMAKE_BINARY_DIR}/flutter-linux-provider-licenses/cmvs")
set(cmvs_stage "${CMAKE_CURRENT_SOURCE_DIR}/stage_linux_notices.py")
set(cmvs_inventory "${cmvs_notices}/cargo-packages.txt")
add_custom_command(OUTPUT "${cmvs_inventory}"
    COMMAND "${Python3_EXECUTABLE}" "${cmvs_stage}"
        "${cmvs_source}" "${cmvs_cargo_dir}" "${cmvs_target}"
        "${CMVS_CARGO}" "${CMVS_RUSTC}" "${cmvs_notices}"
    DEPENDS "${cmvs_archive}" "${cmvs_stage}" "${cmvs_source}/THIRD_PARTY_NOTICES.txt"
        "${cmvs_source}/LICENSE-APACHE" "${cmvs_source}/LICENSE-MIT"
        "${CMAKE_CURRENT_SOURCE_DIR}/../rfvp_runtime/licenses/dasp_sample-0.11.0/LICENSE-MIT"
    VERBATIM)
add_custom_target(aether_cmvs_linux_notices DEPENDS "${cmvs_inventory}")
add_dependencies(aether_cmvs_linux_notices cmvs_host_build)
set_property(TARGET aether_cmvs_linux_notices PROPERTY AETHER_CMVS_NOTICE_INVENTORY "${cmvs_inventory}")
