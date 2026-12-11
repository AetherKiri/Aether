include("${CMAKE_CURRENT_LIST_DIR}/../../../../../vcpkg/triplets/arm64-ios-simulator.cmake")
# The iOS SDK supplies iconv for the standalone archive framework.
set(X_VCPKG_BUILD_GNU_LIBICONV OFF)
if(PORT STREQUAL "openssl")
    # OpenSSL uses its own cross-compilation targets instead of Autoconf's
    # host/build pair. The inherited pair splits its configure shell command.
    unset(VCPKG_MAKE_BUILD_TRIPLET)
endif()
