set(_exhibit_notices "")
if(TARGET aether_exhibit_provider)
    if(NOT BUILD_NATIVE_HOST_MOVIES OR NOT BUILD_NATIVE_HOST_PROVIDER_MEDIA)
        message(FATAL_ERROR "Flutter macOS ExHIBIT requires native movie and provider media support")
    endif()

    set(_exhibit_notices "${CMAKE_CURRENT_BINARY_DIR}/exhibit-notices")
    file(READ "${AETHERKIRI_EXHIBIT_DIR}/third_party/stb/stb_image.h" _stb_header)
    string(FIND "${_stb_header}" "This software is available under 2 licenses" _stb_license_start)
    if(_stb_license_start LESS 0)
        message(FATAL_ERROR "Could not find the pinned ExHIBIT stb_image license")
    endif()
    string(SUBSTRING "${_stb_header}" ${_stb_license_start} -1 _stb_license)
    string(STRIP "${_stb_license}" _stb_license)
    string(REGEX REPLACE "[*]/$" "" _stb_license "${_stb_license}")
    file(WRITE "${_exhibit_notices}/stb_image.txt" "${_stb_license}")

    foreach(_port IN ITEMS boost-locale brotli bzip2 ffmpeg fmt freetype libogg libpng
                           libvorbis lua nlohmann-json openal-soft openssl sdl2 spdlog zlib zstd)
        configure_file(
            "${VCPKG_INSTALLED_DIR}/${VCPKG_TARGET_TRIPLET}/share/${_port}/copyright"
            "${_exhibit_notices}/vcpkg/${_port}.txt" COPYONLY)
    endforeach()
endif()
file(WRITE "${CMAKE_BINARY_DIR}/exhibit-notices-path.txt" "${_exhibit_notices}\n")
