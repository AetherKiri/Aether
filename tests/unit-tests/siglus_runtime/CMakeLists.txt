find_package(libjpeg-turbo CONFIG REQUIRED)
add_executable(siglus-runtime-jpeg
    jpeg_decoder.cpp
    ${CMAKE_SOURCE_DIR}/bridge/siglus_runtime/src/siglus_jpeg_decoder.cpp)
target_compile_features(siglus-runtime-jpeg PRIVATE cxx_std_17)
target_include_directories(siglus-runtime-jpeg PRIVATE
    ${CMAKE_SOURCE_DIR}/bridge/siglus_runtime/src)
target_link_libraries(siglus-runtime-jpeg PRIVATE Catch2::Catch2WithMain
    $<IF:$<TARGET_EXISTS:libjpeg-turbo::turbojpeg>,libjpeg-turbo::turbojpeg,libjpeg-turbo::turbojpeg-static>)
catch_discover_tests(siglus-runtime-jpeg)

if(APPLE)
    enable_language(OBJCXX)
    add_executable(siglus-shared-frame shared_frame.mm
        ${CMAKE_SOURCE_DIR}/bridge/siglus_runtime/src/siglus_shared_frame.mm)
    set_target_properties(siglus-shared-frame PROPERTIES OBJCXX_STANDARD 17)
    target_include_directories(siglus-shared-frame PRIVATE
        ${CMAKE_SOURCE_DIR}/bridge/siglus_runtime/include
        ${CMAKE_SOURCE_DIR}/bridge/siglus_runtime/src)
    target_link_libraries(siglus-shared-frame PRIVATE Catch2::Catch2WithMain
        "-framework Foundation" "-framework CoreVideo" "-framework Metal")
    catch_discover_tests(siglus-shared-frame)
endif()
