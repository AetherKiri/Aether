set(AETHERKIRI_CMVS_DIR "${CMAKE_SOURCE_DIR}/packages/AetherCMVS" CACHE PATH "Pinned AetherCMVS checkout")
set(AETHERKIRI_CMVS_CARGO_TARGET_DIR "${CMAKE_BINARY_DIR}/cmvs-cargo" CACHE PATH "Cargo cache root for Android CMVS")
if(NOT EXISTS "${AETHERKIRI_CMVS_DIR}/crates/cmvs-host/Cargo.toml")
    message(FATAL_ERROR "Initialize packages/AetherCMVS at its pinned revision")
endif()
if(ANDROID_ABI STREQUAL "arm64-v8a")
    set(cmvs_triple aarch64-linux-android)
elseif(ANDROID_ABI STREQUAL "x86_64")
    set(cmvs_triple x86_64-linux-android)
else()
    message(FATAL_ERROR "Unsupported Android CMVS ABI: ${ANDROID_ABI}")
endif()
find_package(Python3 REQUIRED COMPONENTS Interpreter)
if(NOT CMVS_CARGO AND CARGO_EXECUTABLE)
    set(CMVS_CARGO "${CARGO_EXECUTABLE}")
endif()
if(NOT CMVS_RUSTC AND RUSTC_EXECUTABLE)
    set(CMVS_RUSTC "${RUSTC_EXECUTABLE}")
endif()
find_program(CMVS_CARGO NAMES cargo REQUIRED NO_CMAKE_FIND_ROOT_PATH)
find_program(CMVS_RUSTC NAMES rustc REQUIRED NO_CMAKE_FIND_ROOT_PATH)

# The package's Android host builds its locked cmvs-host release crate with
# native audio. Only this optional image targets API 26 and links AAudio.
get_filename_component(cmvs_ndk "${CMAKE_C_COMPILER}" DIRECTORY)
set(cmvs_cc "${cmvs_ndk}/${cmvs_triple}26-clang")
set(cmvs_cxx "${cmvs_ndk}/${cmvs_triple}26-clang++")
if(CMAKE_HOST_WIN32)
    string(APPEND cmvs_cc ".cmd")
    string(APPEND cmvs_cxx ".cmd")
endif()
string(TOUPPER "${cmvs_triple}" cmvs_linker_target)
string(REPLACE "-" "_" cmvs_linker_target "${cmvs_linker_target}")
# Cargo can reuse a fresh workspace artifact after switching between checkouts
# of the same package. Give each checkout its own target directory.
file(REAL_PATH "${AETHERKIRI_CMVS_DIR}" cmvs_source)
string(SHA256 cmvs_checkout "${cmvs_source}")
set(cmvs_cargo_target "${AETHERKIRI_CMVS_CARGO_TARGET_DIR}/${cmvs_checkout}")
set(cmvs_archive "${cmvs_cargo_target}/${cmvs_triple}/release/libcmvs_host.a")
set(cmvs_notices "${CMAKE_CURRENT_BINARY_DIR}/android-rust-notices")
set(cmvs_inventory "${cmvs_notices}/cargo-packages.txt")
set(cargo_notices "${CMAKE_SOURCE_DIR}/bridge/siglus_runtime/build_android.py")
file(GLOB_RECURSE cmvs_notice_overrides CONFIGURE_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/licenses/*")
file(GLOB_RECURSE cmvs_sources CONFIGURE_DEPENDS
    "${AETHERKIRI_CMVS_DIR}/crates/*.rs" "${AETHERKIRI_CMVS_DIR}/crates/*/Cargo.toml")
list(FILTER cmvs_sources EXCLUDE REGEX "/crates/cmvs-profile-research/")
add_custom_command(OUTPUT "${cmvs_archive}" "${cmvs_inventory}"
    COMMAND "${CMAKE_COMMAND}" -E env
        "RUSTC=${CMVS_RUSTC}" "CARGO_PROFILE_RELEASE_DEBUG=1"
        "CARGO_TARGET_DIR=${cmvs_cargo_target}"
        "CC_${cmvs_triple}=${cmvs_cc}" "CXX_${cmvs_triple}=${cmvs_cxx}"
        "AR_${cmvs_triple}=${CMAKE_AR}" "CARGO_TARGET_${cmvs_linker_target}_LINKER=${cmvs_cc}"
        "${Python3_EXECUTABLE}" "${cargo_notices}"
        "${CMVS_RUSTC}" "${cmvs_triple}" "${AETHERKIRI_CMVS_DIR}" "${cmvs_notices}"
        --notice-overrides "${CMAKE_CURRENT_SOURCE_DIR}/licenses"
        "${CMVS_CARGO}" build --locked --message-format=json-render-diagnostics
        --manifest-path "${AETHERKIRI_CMVS_DIR}/Cargo.toml" -p cmvs-host --lib --release --target "${cmvs_triple}"
    DEPENDS ${cmvs_sources} ${cmvs_notice_overrides}
        "${AETHERKIRI_CMVS_DIR}/Cargo.toml" "${AETHERKIRI_CMVS_DIR}/Cargo.lock" "${cargo_notices}"
        "${CMAKE_SOURCE_DIR}/bridge/rfvp_runtime/licenses/dasp_sample-0.11.0/LICENSE-MIT"
    WORKING_DIRECTORY "${AETHERKIRI_CMVS_DIR}" VERBATIM USES_TERMINAL)
add_custom_target(aether_cmvs_android_cargo DEPENDS "${cmvs_archive}" "${cmvs_inventory}")

add_library(aether_cmvs_android_runtime SHARED android_context.cpp
    "${AETHERKIRI_CMVS_DIR}/integrations/aether/cmvs_runtime_provider.cpp")
add_dependencies(aether_cmvs_android_runtime aether_cmvs_android_cargo)
target_compile_features(aether_cmvs_android_runtime PRIVATE cxx_std_17)
set_target_properties(aether_cmvs_android_runtime PROPERTIES CXX_VISIBILITY_PRESET hidden
    AETHER_CMVS_RUST_NOTICES "${cmvs_notices}")
target_include_directories(aether_cmvs_android_runtime PRIVATE
    "${AETHERKIRI_CMVS_DIR}/integrations/aether" "${AETHERKIRI_CMVS_DIR}/crates/cmvs-host")
target_compile_options(aether_cmvs_android_runtime PRIVATE "--target=${cmvs_triple}26")
set(cmvs_exports "${CMAKE_CURRENT_SOURCE_DIR}/android.exports")
# cmvs-native includes standalone NativeActivity glue. The Flutter image
# keeps only the provider entry point and the code it reaches.
target_link_options(aether_cmvs_android_runtime PRIVATE "--target=${cmvs_triple}26"
    "LINKER:--version-script=${cmvs_exports}"
    "LINKER:--exclude-libs,libcmvs_host.a" "LINKER:--gc-sections")
set_property(TARGET aether_cmvs_android_runtime APPEND PROPERTY LINK_DEPENDS "${cmvs_exports}")
target_link_libraries(aether_cmvs_android_runtime PRIVATE engine_api "${cmvs_archive}" aaudio android log m ${CMAKE_DL_LIBS})
