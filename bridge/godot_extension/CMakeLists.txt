cmake_minimum_required(VERSION 3.19)

project(aether_kiri_godot LANGUAGES C CXX)

if(APPLE)
    enable_language(Swift)
endif()

find_package(unofficial-godot-cpp CONFIG REQUIRED)
find_package(spdlog CONFIG REQUIRED)

if(APPLE)
    # godot-cpp publishes Clang-specific debug flags without a language guard.
    # A mixed C++/Swift GDExtension otherwise forwards them to swiftc, which
    # rejects -gdwarf-4 and -g2.
    get_target_property(_godot_cpp_apple_compile_options
        unofficial::godot::cpp INTERFACE_COMPILE_OPTIONS)
    if(_godot_cpp_apple_compile_options)
        string(REPLACE "-gdwarf-4"
            "$<$<COMPILE_LANGUAGE:CXX>:-gdwarf-4>"
            _godot_cpp_apple_compile_options
            "${_godot_cpp_apple_compile_options}")
        string(REPLACE "-g2"
            "$<$<COMPILE_LANGUAGE:CXX>:-g2>"
            _godot_cpp_apple_compile_options
            "${_godot_cpp_apple_compile_options}")
        set_target_properties(unofficial::godot::cpp PROPERTIES
            INTERFACE_COMPILE_OPTIONS "${_godot_cpp_apple_compile_options}"
        )
    endif()

    # godot-cpp also publishes AppleClang's -Wl spelling for Release strip
    # options. Use CMake's driver-neutral LINKER spelling so a mixed target
    # linked by swiftc receives the corresponding -Xlinker arguments.
    get_target_property(_godot_cpp_apple_link_options
        unofficial::godot::cpp INTERFACE_LINK_OPTIONS)
    if(_godot_cpp_apple_link_options)
        string(REPLACE "-Wl,-S" "LINKER:-S"
            _godot_cpp_apple_link_options
            "${_godot_cpp_apple_link_options}")
        string(REPLACE "-Wl,-x" "LINKER:-x"
            _godot_cpp_apple_link_options
            "${_godot_cpp_apple_link_options}")
        string(REPLACE "-Wl,-dead_strip" "LINKER:-dead_strip"
            _godot_cpp_apple_link_options
            "${_godot_cpp_apple_link_options}")
        set_target_properties(unofficial::godot::cpp PROPERTIES
            INTERFACE_LINK_OPTIONS "${_godot_cpp_apple_link_options}"
        )
    endif()

    # The vcpkg include root published by godot-cpp contains C headers whose
    # names overlap iOS SDK headers (notably uuid/uuid.h). Passing that root to
    # Swift breaks the Darwin module under Release whole-module optimization.
    # Keep all godot-cpp headers scoped to its actual C++ consumer.
    foreach(_godot_cpp_include_property IN ITEMS
        INTERFACE_INCLUDE_DIRECTORIES
        INTERFACE_SYSTEM_INCLUDE_DIRECTORIES)
        get_target_property(_godot_cpp_apple_include_directories
            unofficial::godot::cpp ${_godot_cpp_include_property})
        if(_godot_cpp_apple_include_directories)
            set(_godot_cpp_cxx_include_directories "")
            foreach(_godot_cpp_include_directory IN LISTS
                _godot_cpp_apple_include_directories)
                list(APPEND _godot_cpp_cxx_include_directories
                    "$<$<COMPILE_LANGUAGE:CXX>:${_godot_cpp_include_directory}>")
            endforeach()
            set_target_properties(unofficial::godot::cpp PROPERTIES
                ${_godot_cpp_include_property}
                "${_godot_cpp_cxx_include_directories}"
            )
        endif()
    endforeach()
endif()

if(WEB OR EMSCRIPTEN)
    get_target_property(_godot_cpp_compile_options unofficial::godot::cpp INTERFACE_COMPILE_OPTIONS)
    if(_godot_cpp_compile_options)
        string(REPLACE "-sSUPPORT_LONGJMP=emscripten" "-sSUPPORT_LONGJMP=wasm" _godot_cpp_compile_options "${_godot_cpp_compile_options}")
        string(REPLACE "-sWASM_LEGACY_EXCEPTIONS=0" "-sWASM_LEGACY_EXCEPTIONS=1" _godot_cpp_compile_options "${_godot_cpp_compile_options}")
        string(REPLACE "-fexceptions" "-fwasm-exceptions" _godot_cpp_compile_options "${_godot_cpp_compile_options}")
        string(REPLACE "-fno-exceptions" "-fwasm-exceptions" _godot_cpp_compile_options "${_godot_cpp_compile_options}")
        set_target_properties(unofficial::godot::cpp PROPERTIES
            INTERFACE_COMPILE_OPTIONS "${_godot_cpp_compile_options}"
        )
    endif()
    get_target_property(_godot_cpp_link_options unofficial::godot::cpp INTERFACE_LINK_OPTIONS)
    if(_godot_cpp_link_options)
        string(REPLACE "-sSUPPORT_LONGJMP=emscripten" "-sSUPPORT_LONGJMP=wasm" _godot_cpp_link_options "${_godot_cpp_link_options}")
        string(REPLACE "-sWASM_LEGACY_EXCEPTIONS=0" "-sWASM_LEGACY_EXCEPTIONS=1" _godot_cpp_link_options "${_godot_cpp_link_options}")
        string(REPLACE "-fexceptions" "-fwasm-exceptions" _godot_cpp_link_options "${_godot_cpp_link_options}")
        set_target_properties(unofficial::godot::cpp PROPERTIES
            INTERFACE_LINK_OPTIONS "${_godot_cpp_link_options}"
        )
    endif()
endif()

set(AETHERKIRI_GODOT_SOURCES
    src/native_controls_overlay.cpp
    src/mobile_window.cpp
    src/app_icon.cpp
    src/webdav_config.cpp
    src/aether_runtime_player.cpp
    src/game_detection_adapter.cpp
    src/frame_effect_host.cpp
    src/presentation/RuntimePresentationSprite.cpp
)
foreach(_aetherkiri_host_runtime IN ITEMS FLASH TYRANO RENPY)
    if(AETHERKIRI_ENABLE_${_aetherkiri_host_runtime})
        if(_aetherkiri_host_runtime STREQUAL "RENPY")
            list(APPEND AETHERKIRI_GODOT_SOURCES src/renpy_native_player.cpp)
        else()
            string(TOLOWER "${_aetherkiri_host_runtime}" _aetherkiri_host_runtime_lower)
            list(APPEND AETHERKIRI_GODOT_SOURCES src/${_aetherkiri_host_runtime_lower}_player.cpp)
        endif()
    endif()
endforeach()

if(WEB OR EMSCRIPTEN)
    add_executable(aether_kiri_godot ${AETHERKIRI_GODOT_SOURCES})
elseif(IOS)
    add_library(aether_kiri_godot STATIC ${AETHERKIRI_GODOT_SOURCES})
else()
    add_library(aether_kiri_godot SHARED ${AETHERKIRI_GODOT_SOURCES})
endif()

if(NOT (WEB OR EMSCRIPTEN))
    find_package(CURL REQUIRED)
    target_sources(aether_kiri_godot PRIVATE src/webdav_client.cpp src/webdav_request.cpp)
    target_link_libraries(aether_kiri_godot PRIVATE CURL::libcurl)
    target_compile_definitions(aether_kiri_godot PRIVATE AETHERKIRI_WITH_WEBDAV=1)

    add_subdirectory("${CMAKE_SOURCE_DIR}/bridge/xsystem_tools" "${CMAKE_BINARY_DIR}/bridge/xsystem_tools")
    target_link_libraries(aether_kiri_godot PRIVATE aether_xsystem_tools)
    target_compile_definitions(aether_kiri_godot PRIVATE AETHERKIRI_WITH_XSYSTEM_TOOLS=1)
endif()

if(APPLE OR ANDROID)
    add_subdirectory("${CMAKE_SOURCE_DIR}/bridge/archive_import" "${CMAKE_BINARY_DIR}/bridge/archive_import")
    target_sources(aether_kiri_godot PRIVATE src/archive_reader.cpp)
    target_link_libraries(aether_kiri_godot PRIVATE aether_archive_import)
    target_compile_definitions(aether_kiri_godot PRIVATE AETHERKIRI_WITH_ARCHIVE_IMPORT=1)
endif()

if(AETHERKIRI_ENABLE_FLASH AND NOT (WEB OR EMSCRIPTEN))
    add_subdirectory("${CMAKE_SOURCE_DIR}/bridge/flash_runtime" "${CMAKE_BINARY_DIR}/bridge/flash_runtime")
    target_link_libraries(aether_kiri_godot PRIVATE aether_flash_native)
    target_compile_definitions(aether_kiri_godot PRIVATE AETHERKIRI_WITH_FLASH=1)
endif()

if(APPLE)
    if(IOS)
        target_link_libraries(aether_kiri_godot PRIVATE "-framework PhotosUI" "-framework Photos")
        if(AETHERKIRI_ENABLE_RENPY)
            target_sources(aether_kiri_godot PRIVATE src/renpy_native_ios.mm)
            set_source_files_properties(src/renpy_native_ios.mm
                PROPERTIES LANGUAGE CXX COMPILE_FLAGS "-x objective-c++ -fobjc-arc")
        endif()
        target_sources(aether_kiri_godot PRIVATE
            src/mobile_window_ios.mm
            src/ios_game_import.mm)
        set_source_files_properties(src/mobile_window_ios.mm src/ios_game_import.mm
            PROPERTIES LANGUAGE CXX COMPILE_FLAGS "-x objective-c++ -fobjc-arc")
        target_link_libraries(aether_kiri_godot PRIVATE
            "-framework AVKit" "-framework AVFoundation" "-framework CoreMedia"
            "-framework CoreVideo" "-framework QuartzCore")
    elseif(AETHERKIRI_ENABLE_RENPY)
        add_library(aether_renpy_sdl_hook SHARED "${CMAKE_SOURCE_DIR}/bridge/renpy_runtime/sdl_dynamic_hook.cpp")
        add_custom_command(TARGET aether_renpy_sdl_hook POST_BUILD
            COMMAND ${CMAKE_COMMAND} -E make_directory
                "${CMAKE_SOURCE_DIR}/apps/godot_app/bin/macos/$<LOWER_CASE:$<CONFIG>>"
            COMMAND ${CMAKE_COMMAND} -E copy_if_different "$<TARGET_FILE:aether_renpy_sdl_hook>"
                "${CMAKE_SOURCE_DIR}/apps/godot_app/bin/macos/$<LOWER_CASE:$<CONFIG>>/libaether_renpy_sdl_hook.dylib")
        add_dependencies(aether_kiri_godot aether_renpy_sdl_hook)
        target_sources(aether_kiri_godot PRIVATE src/renpy_native_macos.mm)
        set_source_files_properties(src/renpy_native_macos.mm
            PROPERTIES LANGUAGE CXX COMPILE_FLAGS "-x objective-c++ -fobjc-arc")
    endif()
    if(AETHERKIRI_ENABLE_TYRANO)
    file(READ "${CMAKE_SOURCE_DIR}/bridge/tyrano_runtime/host.js" AETHER_TYRANO_HOST_JS)
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
        "${CMAKE_SOURCE_DIR}/bridge/tyrano_runtime/host.js")
    configure_file("${CMAKE_SOURCE_DIR}/bridge/tyrano_runtime/host_script.h.in"
        "${CMAKE_CURRENT_BINARY_DIR}/tyrano_host_script.h" @ONLY)
    target_include_directories(aether_kiri_godot PRIVATE "${CMAKE_CURRENT_BINARY_DIR}")
    target_sources(aether_kiri_godot PRIVATE src/tyrano_webview.mm)
    set_source_files_properties(src/tyrano_webview.mm
        PROPERTIES LANGUAGE CXX COMPILE_FLAGS "-x objective-c++ -fobjc-arc")
    target_link_libraries(aether_kiri_godot PRIVATE "-framework WebKit" "-framework CoreGraphics")
    endif()
    find_package(lz4 CONFIG REQUIRED)
    find_package(LibLZMA REQUIRED)
    target_sources(aether_kiri_godot PRIVATE src/native_controls_overlay.mm src/unity_player.mm
        ../unity_runtime/packed_data.cpp ../unity_runtime/legacy_settings.cpp)
    target_link_libraries(aether_kiri_godot PRIVATE lz4::lz4 LibLZMA::LibLZMA)
    set_source_files_properties(src/unity_player.mm
        PROPERTIES LANGUAGE CXX COMPILE_FLAGS "-x objective-c++ -fobjc-arc")
    set_source_files_properties(src/native_controls_overlay.mm
        PROPERTIES LANGUAGE CXX COMPILE_FLAGS "-x objective-c++ -fobjc-arc")
    target_sources(aether_kiri_godot PRIVATE src/apple_external_texture.mm)
    set_source_files_properties(src/apple_external_texture.mm
        PROPERTIES LANGUAGE CXX COMPILE_FLAGS "-x objective-c++")
    if(IOS)
        # Provider include paths contain third-party C headers (including a
        # uuid/uuid.h that shadows the iOS SDK header). Compile Swift in its
        # own target so the Darwin module sees only SDK headers, then merge
        # the Swift objects into the archive consumed by the Godot exporter.
        add_library(aether_kiri_godot_swift STATIC
            src/apple_app_icon.swift
            src/apple_webdav_config.swift
            src/apple_native_file_picker.swift
            src/apple_save_transfer.swift
            src/apple_save_sync_store.swift
            src/apple_save_sync.swift
            src/apple_storekit.swift
            ../ios_game_import/GameImportStore.swift
            ../ios_game_import/GameImportHost.swift)
        set_property(TARGET aether_kiri_godot_swift PROPERTY
            Swift_LANGUAGE_VERSION 5)
        add_dependencies(aether_kiri_godot aether_kiri_godot_swift)
    else()
        # Keep the macOS dylib itself free of Swift sources so CMake links it
        # with clang++. Linking the dylib through swiftc runs into Xcode 16.2's
        # swift-driver bug: with the phase 2d link flip the single swiftc
        # compile+link invocation now carries the full KiriKiri static closure,
        # and that driver hands the emitted .swiftmodule to ld ("ld: unknown
        # file type in ...swiftmodule"). The Swift objects autolink the Swift
        # runtime through LC_LINKER_OPTION entries, so the CXX link resolves
        # them without the Swift driver.
        add_library(aether_kiri_godot_swift STATIC
            src/apple_app_icon.swift
            src/apple_webdav_config.swift
            src/apple_native_file_picker.swift
            src/apple_save_transfer.swift
            src/apple_save_sync_store.swift
            src/apple_save_sync.swift
            src/apple_storekit.swift)
        set_property(TARGET aether_kiri_godot_swift PROPERTY
            Swift_LANGUAGE_VERSION 5)
        target_link_libraries(aether_kiri_godot PRIVATE aether_kiri_godot_swift)
        # Linking a Swift archive into the closure would otherwise make CMake
        # pick the Swift driver for the dylib — the exact path the Xcode 16.2
        # swift-driver bug lives on.
        set_property(TARGET aether_kiri_godot PROPERTY LINKER_LANGUAGE CXX)
    endif()
    target_link_libraries(aether_kiri_godot PRIVATE
        "-framework CoreVideo"
        "-framework Metal"
        "-framework UniformTypeIdentifiers"
        "-framework Security"
        "-framework StoreKit")
endif()

if(AETHERKIRI_ENABLE_RENPY AND UNIX AND NOT APPLE AND NOT ANDROID AND NOT (WEB OR EMSCRIPTEN))
    add_library(aether_renpy_sdl_hook SHARED "${CMAKE_SOURCE_DIR}/bridge/renpy_runtime/sdl_dynamic_hook.cpp")
    target_link_libraries(aether_renpy_sdl_hook PRIVATE ${CMAKE_DL_LIBS})
    target_sources(aether_kiri_godot PRIVATE src/renpy_native_linux.cpp)
    target_link_libraries(aether_kiri_godot PRIVATE ${CMAKE_DL_LIBS})
    add_dependencies(aether_kiri_godot aether_renpy_sdl_hook)
    add_custom_command(TARGET aether_renpy_sdl_hook POST_BUILD
        COMMAND ${CMAKE_COMMAND} -E make_directory "${CMAKE_SOURCE_DIR}/apps/godot_app/bin/linux/$<LOWER_CASE:$<CONFIG>>"
        COMMAND ${CMAKE_COMMAND} -E copy_if_different "$<TARGET_FILE:aether_renpy_sdl_hook>"
            "${CMAKE_SOURCE_DIR}/apps/godot_app/bin/linux/$<LOWER_CASE:$<CONFIG>>/libaether_renpy_sdl_hook.so")
endif()

if(APPLE AND NOT IOS)
    # Match the macOS Debug preset for direct CMake builds. This file can
    # supply libc++ vector operations shared by the frame readback paths.
    if(CMAKE_SYSTEM_NAME STREQUAL "Darwin" AND CMAKE_CXX_COMPILER_ID MATCHES "Clang$"
       AND NOT "${CMAKE_CXX_FLAGS} ${CMAKE_CXX_FLAGS_DEBUG}" MATCHES "(^|[ \t])-O")
        set_property(SOURCE src/aether_runtime_player.cpp APPEND PROPERTY
            COMPILE_OPTIONS "$<$<CONFIG:Debug>:-Og>")
    endif()

    find_package(VulkanHeaders CONFIG REQUIRED)
    target_sources(aether_kiri_godot PRIVATE
        src/apple_vulkan_external_texture.mm)
    set_source_files_properties(src/apple_vulkan_external_texture.mm
        PROPERTIES LANGUAGE CXX COMPILE_FLAGS "-x objective-c++")
    target_link_libraries(aether_kiri_godot PRIVATE Vulkan::Headers)
endif()

if(ANDROID)
    target_sources(aether_kiri_godot PRIVATE
        src/android_external_texture.cpp)
    target_link_libraries(aether_kiri_godot PRIVATE
        android vulkan ${CMAKE_DL_LIBS})
endif()

if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
    target_link_libraries(aether_kiri_godot PRIVATE ${CMAKE_DL_LIBS})
elseif(WIN32)
    target_link_libraries(aether_kiri_godot PRIVATE advapi32)
endif()

if(ANDROID OR CMAKE_SYSTEM_NAME STREQUAL "Linux")
    set(aether_rust_runtime_count 0)
    foreach(runtime aether_minori_runtime aether_siglus_runtime aether_flash_native aether_cmvs_runtime aether_rfvp_runtime)
        if(runtime STREQUAL "aether_rfvp_runtime" AND TARGET aether_rfvp_android)
            continue() # The Android RFVP archive is linked into its own shared library.
        endif()
        if(TARGET ${runtime})
            math(EXPR aether_rust_runtime_count "${aether_rust_runtime_count} + 1")
        endif()
    endforeach()
    if(aether_rust_runtime_count GREATER 1)
        # Flash, Minori, Siglus, CMVS and RFVP use independent Rust static libraries.
        # Each archive carries the Rust runtime objects it needs. Both GNU ld
        # and lld can see duplicate std/alloc symbols when multiple providers
        # are pulled into the extension, especially with Release LTO. They are
        # built by the same toolchain; keep one definition at the final link.
        target_link_options(aether_kiri_godot PRIVATE
            "LINKER:--allow-multiple-definition")
    endif()
endif()

target_compile_features(aether_kiri_godot PRIVATE cxx_std_17)
foreach(_aetherkiri_host_runtime IN ITEMS FLASH TYRANO RENPY)
    if(AETHERKIRI_ENABLE_${_aetherkiri_host_runtime})
        target_compile_definitions(aether_kiri_godot PRIVATE
            AETHERKIRI_HOST_${_aetherkiri_host_runtime}=1)
    endif()
endforeach()
if(MSVC)
    set_property(TARGET aether_kiri_godot PROPERTY
        MSVC_RUNTIME_LIBRARY "MultiThreadedDLL")
    target_compile_definitions(aether_kiri_godot PRIVATE
        _ITERATOR_DEBUG_LEVEL=0)
    target_compile_options(aether_kiri_godot PRIVATE /U_DEBUG)
endif()
target_compile_definitions(aether_kiri_godot PRIVATE
    $<$<CONFIG:Debug>:DEBUG_ENABLED DEBUG_METHODS_ENABLED>
)
target_include_directories(aether_kiri_godot PRIVATE
    $<$<COMPILE_LANGUAGE:CXX>:${CMAKE_SOURCE_DIR}/abi/include>
)

if(AETHERKIRI_INTERNAL_ENABLED AND
   COMMAND aetherinternal_extend_godot_extension)
    aetherinternal_extend_godot_extension(
        aether_kiri_godot
        "${CMAKE_CURRENT_SOURCE_DIR}/src")
endif()

if(TARGET aetherkiri_wa2_runtime)
    target_link_libraries(aether_kiri_godot PRIVATE aetherkiri_wa2_runtime)
    target_compile_definitions(aether_kiri_godot PRIVATE AETHERKIRI_WITH_WA2=1)
endif()

if(TARGET aether_exhibit_provider)
    target_link_libraries(aether_kiri_godot PRIVATE aether_exhibit_provider)
    target_compile_definitions(aether_kiri_godot PRIVATE AETHERKIRI_WITH_EXHIBIT=1)
endif()

if(TARGET aether_luca_runtime)
    target_link_libraries(aether_kiri_godot PRIVATE aether_luca_runtime)
    target_compile_definitions(aether_kiri_godot PRIVATE AETHERKIRI_WITH_LUCA)
endif()
if(AETHERKIRI_ENABLE_NEXAS)
    aethernexas_extend_godot_extension(aether_kiri_godot)
endif()
if(AETHERKIRI_ENABLE_SOFTPAL_RUNTIME)
    # The provider registers alongside the other independent runtimes in the
    # Godot host. Its private sources stay in the AetherSoftPal submodule.
    aethersoftpal_extend_engine_api(aether_kiri_godot)
    target_compile_definitions(aether_kiri_godot PRIVATE
        AETHERKIRI_WITH_SOFTPAL=1)
endif()

if(TARGET engine_api)
    target_link_libraries(aether_kiri_godot PRIVATE engine_api)
endif()
target_link_libraries(aether_kiri_godot PRIVATE spdlog::spdlog aether_launch_router)
if(TARGET aether_krkr2_runtime)
    # Phase 2d link flip: the KiriKiri runtime glue is linked by the Godot
    # extension host (not engine_api). The extension installs the legacy
    # services table during library init so dispatch can route the built-in
    # "kirikiri" backend into the glue.
    target_link_libraries(aether_kiri_godot PRIVATE aether_krkr2_runtime)
    target_compile_definitions(aether_kiri_godot PRIVATE
        AETHERKIRI_WITH_KRKR2=1)
endif()

# QLIE can also link krkr2core directly. Keep that link after the runtime
# glue so its Linux RESCAN group retains the core modules' dependencies.
if(AETHERKIRI_ENABLE_QLIE)
    if(AETHERKIRI_ENABLE_KRKR2)
        aethereliq_extend_qlie(aether_kiri_godot "${CMAKE_SOURCE_DIR}")
    else()
        aethereliq_extend_qlie(aether_kiri_godot "${CMAKE_SOURCE_DIR}" NO_KRKR2CORE)
    endif()
    aetherkiri_sanitize_openal_link()
    target_compile_definitions(aether_kiri_godot PRIVATE AETHERKIRI_WITH_QLIE=1)
endif()

if(TARGET aether_onscripter_runtime)
    target_link_libraries(aether_kiri_godot PRIVATE
        aether_onscripter_runtime)
    target_compile_definitions(aether_kiri_godot PRIVATE
        AETHERKIRI_WITH_ONSCRIPTER=1)
endif()
if(AETHERKIRI_NATIVE_HOST_FOR_GODOT AND NOT BUILD_NATIVE_HOST_SHARED)
    target_link_libraries(aether_kiri_godot PRIVATE aether_native_host)
    target_compile_definitions(aether_kiri_godot PRIVATE AETHERKIRI_WITH_NATIVE_HOST=1)
endif()
if(TARGET aether_systemnnn_runtime)
    target_link_libraries(aether_kiri_godot PRIVATE aether_systemnnn_runtime)
    target_compile_definitions(aether_kiri_godot PRIVATE AETHERKIRI_WITH_SYSTEMNNN_PROVIDER=1)
endif()
if(TARGET aether_livemaker_runtime)
    target_link_libraries(aether_kiri_godot PRIVATE aether_livemaker_runtime)
    target_compile_definitions(aether_kiri_godot PRIVATE AETHERKIRI_WITH_LIVEMAKER=1)
endif()
if(TARGET aether_shiinario_runtime)
    target_link_libraries(aether_kiri_godot PRIVATE aether_shiinario_runtime)
    target_compile_definitions(aether_kiri_godot PRIVATE AETHERKIRI_WITH_SHIINARIO=1)
endif()
if(TARGET aether_alicesoft_runtime)
    target_link_libraries(aether_kiri_godot PRIVATE aether_alicesoft_runtime)
endif()
if(TARGET aether_system3_runtime)
    if(TARGET aether_alicesoft_runtime)
        target_include_directories(aether_kiri_godot PRIVATE
            "${CMAKE_SOURCE_DIR}/bridge/system3_runtime/include")
    else()
        target_link_libraries(aether_kiri_godot PRIVATE aether_system3_runtime)
    endif()
    target_compile_definitions(aether_kiri_godot PRIVATE AETHERKIRI_WITH_SYSTEM3=1)
endif()
if(TARGET aether_xsystem35_runtime)
    if(TARGET aether_alicesoft_runtime)
        target_include_directories(aether_kiri_godot PRIVATE
            "${CMAKE_SOURCE_DIR}/bridge/xsystem35_runtime/include")
    else()
        target_link_libraries(aether_kiri_godot PRIVATE aether_xsystem35_runtime)
    endif()
    target_compile_definitions(aether_kiri_godot PRIVATE AETHERKIRI_WITH_XSYSTEM35=1)
endif()
if(TARGET aether_xsystem4_runtime)
    target_link_libraries(aether_kiri_godot PRIVATE aether_xsystem4_runtime)
    target_compile_definitions(aether_kiri_godot PRIVATE AETHERKIRI_WITH_XSYSTEM4=1)
endif()
if(TARGET aether_siglus_runtime)
    target_link_libraries(aether_kiri_godot PRIVATE
        aether_siglus_runtime)
    target_compile_definitions(aether_kiri_godot PRIVATE
        AETHERKIRI_WITH_SIGLUS=1)
endif()
if(TARGET aether_mages_runtime)
    target_link_libraries(aether_kiri_godot PRIVATE
        aether_mages_runtime)
    target_compile_definitions(aether_kiri_godot PRIVATE
        AETHERKIRI_WITH_MAGES=1)
endif()
set(_n2_publish "")
if(TARGET aether_n2system_runtime)
    target_link_libraries(aether_kiri_godot PRIVATE aether_n2system_runtime)
    target_compile_definitions(aether_kiri_godot PRIVATE AETHERKIRI_WITH_N2SYSTEM=1)
    get_target_property(_n2_stage aether_n2system_runtime AETHERKIRI_N2SYSTEM_STAGE)
    get_target_property(_n2_publish aether_n2system_runtime AETHERKIRI_N2SYSTEM_PUBLISH_DIR)
    find_package(Python3 REQUIRED COMPONENTS Interpreter)
    # A NativeAOT-only update need not relink the extension. Run staging on
    # every requested extension build, after the host package is published.
    # CMP0112 NEW keeps TARGET_FILE_DIR from adding a reverse dependency on
    # the extension and forming a cycle with the explicit dependency below.
    if(NOT IOS AND NOT ANDROID)
        cmake_policy(PUSH)
        cmake_policy(SET CMP0112 NEW)
        add_custom_target(aether_n2system_stage ALL
            COMMAND "${Python3_EXECUTABLE}" "${CMAKE_SOURCE_DIR}/tools/stage_n2system_runtime.py"
                --manifest "${CMAKE_BINARY_DIR}/n2system-runtime-publish.txt"
                --destination "${CMAKE_SOURCE_DIR}/apps/godot_app/bin/${_n2_stage}/$<LOWER_CASE:$<CONFIG>>/n2system-runtime"
            COMMAND "${Python3_EXECUTABLE}" "${CMAKE_SOURCE_DIR}/tools/stage_n2system_runtime.py"
                --manifest "${CMAKE_BINARY_DIR}/n2system-runtime-publish.txt"
                --destination "$<TARGET_FILE_DIR:aether_kiri_godot>/n2system-runtime"
            DEPENDS aether_n2system_host
            COMMENT "Staging N2System host, fonts and isolated native dependencies"
            VERBATIM)
        cmake_policy(POP)
        add_dependencies(aether_kiri_godot aether_n2system_stage)
    endif()
endif()
if(TARGET aether_majiro_runtime)
    target_link_libraries(aether_kiri_godot PRIVATE aether_majiro_runtime)
    target_compile_definitions(aether_kiri_godot PRIVATE AETHERKIRI_WITH_MAJIRO=1)
endif()
if(TARGET aether_entisgls_runtime)
    target_link_libraries(aether_kiri_godot PRIVATE aether_entisgls_runtime)
    target_compile_definitions(aether_kiri_godot PRIVATE AETHERKIRI_WITH_ENTISGLS=1)
endif()
if(TARGET aether_cmvs_runtime)
    target_link_libraries(aether_kiri_godot PRIVATE aether_cmvs_runtime)
    target_compile_definitions(aether_kiri_godot PRIVATE AETHERKIRI_WITH_CMVS=1)
endif()
if(TARGET aether_minori_runtime)
    target_link_libraries(aether_kiri_godot PRIVATE
        aether_minori_runtime)
    target_compile_definitions(aether_kiri_godot PRIVATE
        AETHERKIRI_WITH_MINORI=1)
endif()
get_property(_private_runtime_targets GLOBAL
    PROPERTY AETHERKIRI_PRIVATE_RUNTIME_TARGETS)
if(IOS)
    # Godot links this static extension archive directly into the app; it
    # does not follow CMake target dependencies. Include the isolated Swift
    # objects and optional native provider archives in that one archive.
    find_program(AETHERKIRI_LIBTOOL_EXECUTABLE libtool REQUIRED)
    set(AETHERKIRI_MERGED_GODOT_ARCHIVE
        "${CMAKE_CURRENT_BINARY_DIR}/libaether_kiri_godot_merged.a")
    set(AETHERKIRI_IOS_ARCHIVES
        "$<TARGET_FILE:aether_kiri_godot>"
        "$<TARGET_FILE:aether_kiri_godot_swift>")
    # Static archives do not include their dependencies. The settings loader
    # is shared by game hooks and standalone providers and must be bundled too.
    foreach(_support_target IN ITEMS aether_game_hooks aether_game_text_settings aether_archive_import aetherunzip)
        if(TARGET ${_support_target})
            target_link_libraries(aether_kiri_godot PRIVATE ${_support_target})
            list(APPEND AETHERKIRI_IOS_ARCHIVES "$<TARGET_FILE:${_support_target}>")
        endif()
    endforeach()
    if(TARGET aetherkiri_wa2_runtime)
        list(APPEND AETHERKIRI_IOS_ARCHIVES "$<TARGET_FILE:aetherkiri_wa2_runtime>")
    endif()
    if(TARGET aether_flash_native)
        list(APPEND AETHERKIRI_IOS_ARCHIVES "$<TARGET_FILE:aether_flash_native>")
    endif()
    if(TARGET aether_cmvs_runtime)
        list(APPEND AETHERKIRI_IOS_ARCHIVES "$<TARGET_FILE:aether_cmvs_runtime>" "$<TARGET_FILE:aether_cmvs_rust>")
    endif()
    if(TARGET aether_minori_runtime)
        list(APPEND AETHERKIRI_IOS_ARCHIVES
            "$<TARGET_FILE:aether_minori_runtime>")
    endif()
    set(_runtime_targets_to_bundle aether_game_detection aether_launch_router aether_xsystem_tools)
    if(TARGET aether_openal_device_follower)
        list(APPEND _runtime_targets_to_bundle aether_openal_device_follower)
    endif()
    if(AETHERKIRI_NATIVE_HOST_FOR_GODOT AND NOT BUILD_NATIVE_HOST_SHARED)
        list(APPEND _runtime_targets_to_bundle aether_native_host)
    endif()
    if(TARGET aether_systemnnn_runtime)
        list(APPEND _runtime_targets_to_bundle aether_systemnnn_runtime emberfall-sdl emberfall-scene emberfall-render
            nnn-script-core nnn-game-audio nnn-dwq-core nnn-image-core nnn-png-core nnn-archive-core)
    endif()
    if(TARGET aether_livemaker_runtime)
        list(APPEND _runtime_targets_to_bundle aether_livemaker_runtime)
    endif()
    if(TARGET aether_shiinario_runtime)
        list(APPEND _runtime_targets_to_bundle aether_shiinario_runtime openshiina_core openshiina_audio audio_codecs miniz)
    endif()
    if(TARGET aether_n2system_runtime)
        list(APPEND _runtime_targets_to_bundle aether_n2system_runtime aether_n2system_native_host)
    endif()
    if(TARGET aether_exhibit_provider)
        list(APPEND _runtime_targets_to_bundle aether_exhibit_provider aether_exhibit_core)
    endif()
    if(TARGET aether_luca_runtime)
        list(APPEND _runtime_targets_to_bundle aether_luca_runtime aether_luca_core)
    endif()
    if(AETHERKIRI_ENABLE_NEXAS)
        list(APPEND _runtime_targets_to_bundle
            nexas_abi nexas_save_store nexas_runtime nexas_vm_core)
    endif()
    # A private archive change must invalidate the same generated source as
    # a public runtime change, otherwise libtool never replaces the old code.
    list(APPEND _runtime_targets_to_bundle ${_private_runtime_targets})
    list(REMOVE_DUPLICATES _runtime_targets_to_bundle)
    if(_runtime_targets_to_bundle)
        set(_runtime_archives)
        foreach(_target IN LISTS _runtime_targets_to_bundle)
            list(APPEND _runtime_archives "$<TARGET_FILE:${_target}>")
        endforeach()
        # Recreate the merged extension when a runtime archive is rebuilt on its own.
        set(_archive_anchor "${CMAKE_CURRENT_BINARY_DIR}/runtime_archive_anchor.cpp")
        add_custom_command(OUTPUT "${_archive_anchor}"
            COMMAND "${CMAKE_COMMAND}" -E touch "${_archive_anchor}"
            DEPENDS ${_runtime_targets_to_bundle} ${_runtime_archives}
            VERBATIM)
        target_sources(aether_kiri_godot PRIVATE "${_archive_anchor}")
        list(APPEND AETHERKIRI_IOS_ARCHIVES ${_runtime_archives})
    endif()
    if(TARGET softpal_runtime)
        list(APPEND AETHERKIRI_IOS_ARCHIVES
            "$<TARGET_FILE:softpal_runtime>")
    endif()
    if(TARGET sp_vm_core)
        list(APPEND AETHERKIRI_IOS_ARCHIVES
            "$<TARGET_FILE:sp_vm_core>")
    endif()
    add_custom_command(TARGET aether_kiri_godot POST_BUILD
        COMMAND "${AETHERKIRI_LIBTOOL_EXECUTABLE}" -static -toc64 -no_warning_for_no_symbols
            -o "${AETHERKIRI_MERGED_GODOT_ARCHIVE}"
            ${AETHERKIRI_IOS_ARCHIVES}
        COMMAND "${CMAKE_COMMAND}" -E copy_if_different
            "${AETHERKIRI_MERGED_GODOT_ARCHIVE}"
            "$<TARGET_FILE:aether_kiri_godot>"
        VERBATIM)
endif()
if(_private_runtime_targets)
    target_link_libraries(aether_kiri_godot PRIVATE ${_private_runtime_targets})
endif()
set(_runtime_targets ${_private_runtime_targets})
if(TARGET aether_luca_runtime)
    list(APPEND _runtime_targets aether_luca_runtime)
endif()
if(TARGET aether_livemaker_host)
    if(NOT IOS)
        list(APPEND _runtime_targets aether_livemaker_host)
    endif()
    # Relink the extension when the managed core changes so the post-build
    # deployment also refreshes an existing editor installation.
    set_property(TARGET aether_kiri_godot APPEND PROPERTY LINK_DEPENDS "$<TARGET_FILE:aether_livemaker_host>")
endif()
if(TARGET aether_rfvp_android)
    list(APPEND _runtime_targets aether_rfvp_android)
endif()
if(TARGET aether_majiro_runtime)
    list(APPEND _runtime_targets aether_majiro_runtime)
endif()
if(TARGET systemnnn)
    add_dependencies(aether_kiri_godot systemnnn)
    list(APPEND _runtime_targets systemnnn)
endif()
if(ANDROID AND TARGET aether_n2system_runtime)
    get_target_property(_n2_shared_targets aether_n2system_runtime AETHERKIRI_N2SYSTEM_SHARED_TARGETS)
    list(APPEND _runtime_targets ${_n2_shared_targets})
endif()
if(TARGET aether_entisgls_runtime)
    list(APPEND _runtime_targets aether_entisgls_runtime)
endif()
if(TARGET aether_alicesoft_runtime)
    list(APPEND _runtime_targets aether_alicesoft_runtime)
else()
    if(TARGET aether_system3_runtime)
        list(APPEND _runtime_targets aether_system3_runtime)
    endif()
    if(TARGET aether_xsystem35_runtime)
        list(APPEND _runtime_targets aether_xsystem35_runtime)
    endif()
endif()
set(_runtime_libraries "")
set(_runtime_frameworks "")
if(IOS AND TARGET aether_livemaker_host)
    get_target_property(_lm_framework aether_livemaker_host AETHER_LIVEMAKER_FRAMEWORK)
    string(APPEND _runtime_frameworks "${_lm_framework}\n")
endif()
foreach(_runtime IN LISTS _runtime_targets)
    get_target_property(_runtime_type "${_runtime}" TYPE)
    if(_runtime_type STREQUAL "SHARED_LIBRARY")
        string(APPEND _runtime_libraries "$<TARGET_FILE:${_runtime}>\n")
        if(IOS)
            get_target_property(_runtime_framework "${_runtime}" FRAMEWORK)
            if(NOT _runtime_framework)
                message(FATAL_ERROR "iOS runtime ${_runtime} must be packaged as a framework")
            endif()
            string(APPEND _runtime_frameworks "$<TARGET_BUNDLE_DIR:${_runtime}>\n")
        endif()
        if(APPLE AND NOT IOS)
            set(_runtime_stage "macos")
        elseif(WIN32)
            set(_runtime_stage "windows")
        elseif(UNIX AND NOT ANDROID AND NOT IOS)
            set(_runtime_stage "linux")
        else()
            unset(_runtime_stage)
        endif()
        if(_runtime_stage)
            set(_runtime_destination "${CMAKE_SOURCE_DIR}/apps/godot_app/bin/${_runtime_stage}/$<LOWER_CASE:$<CONFIG>>")
            add_custom_command(TARGET aether_kiri_godot POST_BUILD
                COMMAND ${CMAKE_COMMAND} -E make_directory "${_runtime_destination}"
                COMMAND ${CMAKE_COMMAND} -E copy_if_different
                    "$<TARGET_FILE:${_runtime}>" "${_runtime_destination}/$<TARGET_FILE_NAME:${_runtime}>"
                VERBATIM)
        endif()
    endif()
endforeach()
# Export scripts consume the configured build's list, so disabled
# providers cannot accidentally be packaged from stale editor staging files.
file(GENERATE OUTPUT "${CMAKE_BINARY_DIR}/runtime-libraries-$<LOWER_CASE:$<CONFIG>>.txt"
    CONTENT "${_runtime_libraries}")
if(IOS)
    file(GENERATE OUTPUT "${CMAKE_BINARY_DIR}/runtime-frameworks-$<LOWER_CASE:$<CONFIG>>.txt"
        CONTENT "${_runtime_frameworks}")
endif()
if(TARGET aether_rfvp_runtime)
    target_link_libraries(aether_kiri_godot PRIVATE aether_rfvp_runtime)
    target_compile_definitions(aether_kiri_godot PRIVATE AETHERKIRI_WITH_RFVP=1)
endif()
if(TARGET krkr2plugin)
    if(WEB OR EMSCRIPTEN)
        # krkr2plugin has cyclic static dependencies with sub-plugin targets.
        # Force-load the archive by path exactly once; leave target-based
        # krkr2plugin links as normal archives so repeated dependency scans do
        # not produce duplicate symbols under wasm-ld.
        add_dependencies(aether_kiri_godot krkr2plugin)
        target_link_libraries(aether_kiri_godot PRIVATE
            "$<LINK_LIBRARY:WHOLE_ARCHIVE,$<TARGET_FILE:krkr2plugin>>"
        )
    else()
        set_property(TARGET aether_kiri_godot PROPERTY LINK_LIBRARY_OVERRIDE_krkr2plugin WHOLE_ARCHIVE)
    endif()
endif()

target_link_libraries(aether_kiri_godot PRIVATE
    "$<LINK_LIBRARY:WHOLE_ARCHIVE,unofficial::godot::cpp>"
)

# impacto's texture loaders (DDS, STBI/PNG, GXT, BNTX, WebP) and audio stream
# decoders self-register through file-local statics
# (`static bool _registered = ...`). As a plain static archive those objects
# carry no externally referenced symbols, so the linker drops them, the
# registries stay empty, and every game texture fails with
# "No loader for texture" / "using fallback" (red placeholder stripes on the
# MO8 PC layout). Force-link the whole archive so the registrations run.
if(TARGET impacto)
    get_target_property(impacto_type impacto TYPE)
    if(impacto_type STREQUAL "STATIC_LIBRARY")
        set_property(TARGET aether_kiri_godot
            PROPERTY LINK_LIBRARY_OVERRIDE_impacto WHOLE_ARCHIVE)
    endif()
endif()

set(AETHERKIRI_EXTENSION_RPATH "@loader_path")
if(UNIX AND NOT APPLE AND NOT EMSCRIPTEN)
    # The staged Linux extension and engine API live next to each other.
    set(AETHERKIRI_EXTENSION_RPATH "$ORIGIN")
endif()

set_target_properties(aether_kiri_godot PROPERTIES
    OUTPUT_NAME "aether_kiri_godot"
    BUILD_WITH_INSTALL_RPATH TRUE
    INSTALL_RPATH "${AETHERKIRI_EXTENSION_RPATH}"
)

aetherkiri_limit_runtime_exports(aether_kiri_godot GODOT_EXTENSION)

if(APPLE AND NOT IOS AND TARGET engine_api)
    # Godot exports the libraries referenced by aether_kiri.gdextension from
    # apps/godot_app/bin. Keep that staging directory tied to the actual CMake
    # outputs so an export cannot silently package an older runtime.
    set(_aetherkiri_macos_godot_bin
        "${CMAKE_CURRENT_SOURCE_DIR}/../../apps/godot_app/bin/macos/$<LOWER_CASE:$<CONFIG>>")
    add_custom_command(TARGET aether_kiri_godot POST_BUILD
        COMMAND ${CMAKE_COMMAND} -E make_directory
            "${_aetherkiri_macos_godot_bin}"
        COMMAND ${CMAKE_COMMAND} -E copy_if_different
            "$<TARGET_FILE:aether_kiri_godot>"
            "${_aetherkiri_macos_godot_bin}/libaether_kiri_godot.dylib"
        COMMAND ${CMAKE_COMMAND} -E copy_if_different
            "$<TARGET_FILE:engine_api>"
            "${_aetherkiri_macos_godot_bin}/libengine_api.dylib"
        VERBATIM
    )
    if(TARGET aether_renpy_sdl_hook)
        add_custom_command(TARGET aether_kiri_godot POST_BUILD
            COMMAND ${CMAKE_COMMAND} -E copy_if_different
                "$<TARGET_FILE:aether_renpy_sdl_hook>"
                "${_aetherkiri_macos_godot_bin}/libaether_renpy_sdl_hook.dylib"
            VERBATIM)
    endif()
endif()

if(WIN32)
    string(TOLOWER "${CMAKE_BUILD_TYPE}" AETHERKIRI_WINDOWS_CONFIG_DIR)
    if(NOT AETHERKIRI_WINDOWS_CONFIG_DIR)
        set(AETHERKIRI_WINDOWS_CONFIG_DIR "$<LOWER_CASE:$<CONFIG>>")
    endif()
    set(AETHERKIRI_WINDOWS_STAGE_DIR
        "${CMAKE_SOURCE_DIR}/apps/godot_app/bin/windows/${AETHERKIRI_WINDOWS_CONFIG_DIR}")
    add_custom_command(TARGET aether_kiri_godot POST_BUILD
        COMMAND ${CMAKE_COMMAND} -E make_directory
                "${AETHERKIRI_WINDOWS_STAGE_DIR}"
        COMMAND ${CMAKE_COMMAND} -E copy_if_different
                "$<TARGET_FILE:aether_kiri_godot>"
                "${AETHERKIRI_WINDOWS_STAGE_DIR}/aether_kiri_godot.dll"
        VERBATIM
    )
    if(TARGET engine_api)
        add_custom_command(TARGET aether_kiri_godot POST_BUILD
            COMMAND ${CMAKE_COMMAND} -E copy_if_different
                    "$<TARGET_FILE:engine_api>"
                    "${AETHERKIRI_WINDOWS_STAGE_DIR}/engine_api.dll"
            VERBATIM
        )
    endif()
endif()

if(WEB OR EMSCRIPTEN)
    function(aetherkiri_find_web_pic_system_archive out_var archive_name)
        execute_process(
            COMMAND
                ${CMAKE_CXX_COMPILER}
                -pthread
                -fwasm-exceptions
                -sWASM_LEGACY_EXCEPTIONS=1
                -sSIDE_MODULE=1
                --print-file-name=${archive_name}
            OUTPUT_VARIABLE _archive_path
            OUTPUT_STRIP_TRAILING_WHITESPACE
        )
        get_filename_component(_archive_dir "${_archive_path}" DIRECTORY)
        set(_pic_archive_path "${_archive_dir}/pic/${archive_name}")
        if(EXISTS "${_pic_archive_path}")
            set(${out_var} "${_pic_archive_path}" PARENT_SCOPE)
        elseif(EXISTS "${_archive_path}" AND _archive_path MATCHES "/pic/")
            set(${out_var} "${_archive_path}" PARENT_SCOPE)
        else()
            string(REGEX REPLACE "\\.a$" "" _embuilder_name "${archive_name}")
            message(FATAL_ERROR
                "${archive_name} PIC archive was not found. "
                "Run `embuilder --pic build ${_embuilder_name}` after activating Emscripten."
            )
        endif()
    endfunction()

    aetherkiri_find_web_pic_system_archive(AETHERKIRI_WEB_LIBCXX_LEGACYEXCEPT libc++-mt-legacyexcept.a)
    aetherkiri_find_web_pic_system_archive(AETHERKIRI_WEB_LIBUNWIND_LEGACYEXCEPT libunwind-mt-legacyexcept.a)
    aetherkiri_find_web_pic_system_archive(AETHERKIRI_WEB_LIBCXXABI_LEGACYEXCEPT libc++abi-mt-legacyexcept.a)
    target_sources(aether_kiri_godot PRIVATE
        src/web_longjmp_stubs.cpp
    )
    target_compile_options(aether_kiri_godot PRIVATE
        -pthread
        -msimd128
        -sSUPPORT_LONGJMP=wasm
        -sWASM_LEGACY_EXCEPTIONS=1
        $<$<COMPILE_LANGUAGE:CXX>:-fwasm-exceptions>
    )
    target_link_options(aether_kiri_godot PRIVATE
        -pthread
        -msimd128
        -sSIDE_MODULE=1
        -sSUPPORT_LONGJMP=wasm
        -sWASM_LEGACY_EXCEPTIONS=1
        -fwasm-exceptions
        -Wl,--whole-archive
        "${AETHERKIRI_WEB_LIBCXX_LEGACYEXCEPT}"
        "${AETHERKIRI_WEB_LIBUNWIND_LEGACYEXCEPT}"
        "${AETHERKIRI_WEB_LIBCXXABI_LEGACYEXCEPT}"
        -Wl,--no-whole-archive
    )
    set_target_properties(aether_kiri_godot PROPERTIES
        PREFIX ""
        SUFFIX ".wasm"
    )
endif()
