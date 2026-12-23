set(VCPKG_TARGET_ARCHITECTURE arm64)
set(VCPKG_CRT_LINKAGE dynamic)
set(VCPKG_LIBRARY_LINKAGE dynamic)
set(VCPKG_CMAKE_SYSTEM_NAME Linux)
set(VCPKG_BUILD_TYPE release)
# Link SDL3 and its satellites statically into libaether_alicesoft_runtime.so
# so its version script binds and hides all SDL3 symbols away from libSDL2-2.0.so.0.
if(PORT MATCHES "^sdl3(-mixer|-ttf)?$")
    set(VCPKG_LIBRARY_LINKAGE static)
endif()
