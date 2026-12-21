if(NOT TARGET aether_system3_runtime AND NOT TARGET aether_xsystem35_runtime)
    return()
endif()

# Keep both SDL3-based AliceSoft runtimes in a single isolated dynamic image so
# they share one copy of SDL3 without colliding with SDL2 runtimes, Godot's
# embedded SDL3, or each other's Objective-C classes on Apple platforms.
add_library(aether_alicesoft_runtime SHARED src/empty.cpp)
set_target_properties(aether_alicesoft_runtime PROPERTIES
    CXX_VISIBILITY_PRESET hidden
    C_VISIBILITY_PRESET hidden
    VISIBILITY_INLINES_HIDDEN YES)

set(_alicesoft_exports "")
if(TARGET aether_system3_runtime)
    target_link_libraries(aether_alicesoft_runtime PRIVATE
        "$<LINK_LIBRARY:WHOLE_ARCHIVE,aether_system3_runtime>")
    list(APPEND _alicesoft_exports "aetherkiri_system3_get_runtime_provider")
endif()
if(TARGET aether_xsystem35_runtime)
    target_link_libraries(aether_alicesoft_runtime PRIVATE
        "$<LINK_LIBRARY:WHOLE_ARCHIVE,aether_xsystem35_runtime>")
    list(APPEND _alicesoft_exports "aetherkiri_xsystem35_get_runtime_provider")
endif()

if(APPLE)
    foreach(_sym IN LISTS _alicesoft_exports)
        target_link_options(aether_alicesoft_runtime PRIVATE
            "LINKER:-exported_symbol,_${_sym}")
    endforeach()
    set_target_properties(aether_alicesoft_runtime PROPERTIES
        BUILD_WITH_INSTALL_RPATH TRUE
        INSTALL_RPATH "@loader_path")
    if(IOS)
        set(AETHER_ALICESOFT_IOS_PLATFORM iPhoneOS)
        if(CMAKE_OSX_SYSROOT MATCHES "[Ss]imulator")
            set(AETHER_ALICESOFT_IOS_PLATFORM iPhoneSimulator)
        endif()
        set_target_properties(aether_alicesoft_runtime PROPERTIES
            FRAMEWORK TRUE
            OUTPUT_NAME AetherAliceSoft
            MACOSX_FRAMEWORK_INFO_PLIST "${CMAKE_CURRENT_LIST_DIR}/ios_framework.plist.in"
            MACOSX_FRAMEWORK_IDENTIFIER org.aetherkiri.alicesoft
            MACOSX_FRAMEWORK_SHORT_VERSION_STRING 1.0
            MACOSX_FRAMEWORK_BUNDLE_VERSION 1
            INSTALL_NAME_DIR "@rpath"
            BUILD_WITH_INSTALL_NAME_DIR TRUE)
    endif()
elseif(UNIX)
    # Use a version script instead of --exclude-libs,ALL because the latter
    # hides default-visibility symbols defined inside WHOLE_ARCHIVE inputs.
    set(_alicesoft_elf_exports "{\n  global:\n")
    foreach(_sym IN LISTS _alicesoft_exports)
        string(APPEND _alicesoft_elf_exports "    ${_sym};\n")
    endforeach()
    string(APPEND _alicesoft_elf_exports "  local: *;\n};\n")
    set(_alicesoft_version_script "${CMAKE_CURRENT_BINARY_DIR}/alicesoft_runtime.exports")
    file(WRITE "${_alicesoft_version_script}" "${_alicesoft_elf_exports}")
    target_link_options(aether_alicesoft_runtime PRIVATE
        "LINKER:--version-script=${_alicesoft_version_script}"
        "LINKER:-z,defs")
    set_property(TARGET aether_alicesoft_runtime APPEND PROPERTY
        LINK_DEPENDS "${_alicesoft_version_script}")
    set_target_properties(aether_alicesoft_runtime PROPERTIES
        BUILD_WITH_INSTALL_RPATH TRUE
        INSTALL_RPATH "$ORIGIN")
endif()
