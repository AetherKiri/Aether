include("${CMAKE_CURRENT_LIST_DIR}/../../../../../vcpkg/triplets/arm64-ios-simulator.cmake")
# The iOS SDK supplies iconv for the standalone archive framework.
set(X_VCPKG_BUILD_GNU_LIBICONV OFF)
