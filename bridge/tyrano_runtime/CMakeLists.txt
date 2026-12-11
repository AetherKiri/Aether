file(READ "${CMAKE_CURRENT_SOURCE_DIR}/host.js" AETHER_TYRANO_HOST_JS)
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/host.js")
configure_file(host_script.h.in tyrano_host_script.h @ONLY)

add_library(aether_tyrano_apple OBJECT apple/tyrano_webview.mm)
set_source_files_properties(apple/tyrano_webview.mm
    PROPERTIES LANGUAGE CXX COMPILE_FLAGS "-x objective-c++ -fobjc-arc")
target_compile_features(aether_tyrano_apple PRIVATE cxx_std_17)
target_include_directories(aether_tyrano_apple PUBLIC "${CMAKE_CURRENT_SOURCE_DIR}/apple"
    PRIVATE "${CMAKE_CURRENT_BINARY_DIR}")
target_link_libraries(aether_tyrano_apple PUBLIC
    "-framework WebKit" "-framework CoreGraphics" "-framework UniformTypeIdentifiers")
if(IOS)
    target_link_libraries(aether_tyrano_apple PUBLIC "-framework UIKit")
else()
    target_link_libraries(aether_tyrano_apple PUBLIC "-framework AppKit")
endif()
set_property(TARGET aether_tyrano_apple PROPERTY POSITION_INDEPENDENT_CODE ON)
