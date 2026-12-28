# The legacy Intel player targets an older macOS version than the Aether app.
include("${CMAKE_CURRENT_LIST_DIR}/x64-osx.cmake")
set(VCPKG_OSX_DEPLOYMENT_TARGET 10.15)
