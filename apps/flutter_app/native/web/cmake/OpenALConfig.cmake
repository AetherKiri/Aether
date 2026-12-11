# KiriKiri's native targets use the same OpenAL API as the Web movie host.
# Emscripten implements it in Web Audio and provides the headers in its sysroot.
if(NOT TARGET OpenAL::OpenAL)
    add_library(OpenAL::OpenAL INTERFACE IMPORTED GLOBAL)
    target_link_libraries(OpenAL::OpenAL INTERFACE openal)
    # The Emscripten header leaves the calling convention implicit.
    target_compile_definitions(OpenAL::OpenAL INTERFACE ALC_APIENTRY=)
endif()
