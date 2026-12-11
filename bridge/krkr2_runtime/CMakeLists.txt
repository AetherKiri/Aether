cmake_minimum_required(VERSION 3.19)

project(aether_krkr2_runtime LANGUAGES C CXX)

# The KiriKiri (krkr2) engine runtime glue: the legacy engine_api
# implementation plus host-side texture recycle/audio services. engine_api
# keeps the provider registry and dispatch layer only and consumes this
# library through the installable legacy services table
# (aether_krkr2_install_legacy_services); the Godot extension host links the
# glue so engine_api itself stays free of KiriKiri symbols (Phase 2d).
if(NOT TARGET krkr2core OR NOT TARGET krkr2plugin)
    message(FATAL_ERROR
        "aether_krkr2_runtime requires the krkr2core and krkr2plugin targets.")
endif()

set(KRKR2_RUNTIME_SOURCES
    src/krkr2_legacy_engine_api.cpp
    src/krkr2_legacy_services.cpp
    src/krkr2_host_hooks.cpp
)

add_library(aether_krkr2_runtime STATIC ${KRKR2_RUNTIME_SOURCES})

if(NOT BUILD_GODOT_EXTENSION AND
   (BUILD_FLUTTER_MACOS_HOST OR BUILD_FLUTTER_IOS_HOST OR BUILD_FLUTTER_ANDROID_HOST))
    target_sources(aether_krkr2_runtime PRIVATE src/flutter_text_editor.cpp)
    target_compile_definitions(aether_krkr2_runtime PRIVATE AETHER_KRKR2_FLUTTER_TEXT_INPUT)
endif()

if(ANDROID AND BUILD_FLUTTER_ANDROID_HOST AND NOT BUILD_GODOT_EXTENSION)
    target_compile_definitions(aether_krkr2_runtime PRIVATE AETHER_KRKR2_FLUTTER_ANDROID_ALERTS)
endif()

target_compile_features(aether_krkr2_runtime PRIVATE cxx_std_17)
target_include_directories(aether_krkr2_runtime
    PRIVATE
        "${CMAKE_CURRENT_SOURCE_DIR}/src"
        "${CMAKE_SOURCE_DIR}/abi/include"
        "${CMAKE_SOURCE_DIR}/abi/src"
)

# Mirror the engine_api export-macro compilation context so the moved
# translation units produce the same symbol visibility as before the split.
if(WEB OR EMSCRIPTEN)
    target_compile_definitions(aether_krkr2_runtime PRIVATE
        ENGINE_API_EXPORT_SYMBOLS)
elseif(IOS)
    # The iOS hosts consume these static objects through the legacy table.
    # Keep them out of the final Mach-O dynamic export surface.
    set_target_properties(aether_krkr2_runtime PROPERTIES
        C_VISIBILITY_PRESET hidden
        CXX_VISIBILITY_PRESET hidden
        VISIBILITY_INLINES_HIDDEN YES
    )
else()
    target_compile_definitions(aether_krkr2_runtime PRIVATE
        ENGINE_API_BUILD_SHARED)
endif()

# krkr2 link block (moved verbatim from the engine_api library, now abi/).
if(WEB OR EMSCRIPTEN)
    # The Web side module force-loads krkr2plugin once at the final link.
    # Keep this dependency normal here so CMake can repeat cyclic static
    # libs without whole-archive duplicate symbols.
    target_link_libraries(aether_krkr2_runtime PRIVATE krkr2core krkr2plugin)
else()
    # Keep static NCB registration objects from krkr2plugin alive in the
    # final native engine_api link as well.
    set(_KRKR2PLUGIN_LINK_ITEM "$<LINK_LIBRARY:WHOLE_ARCHIVE,krkr2plugin>")
    target_link_libraries(aether_krkr2_runtime PRIVATE
        krkr2core ${_KRKR2PLUGIN_LINK_ITEM})

    if(LINUX)
        # The runtime modules have circular static-library dependencies.
        # Re-scan them after all consumers have been seen so platform
        # implementations from core_environ_module are retained.
        target_link_libraries(aether_krkr2_runtime PRIVATE
            "$<LINK_GROUP:RESCAN,core_base_module,core_environ_module,core_extension_module,core_plugin_module,core_movie_module,core_sound_module,core_visual_module,core_utils_module,tvpgl_simd,tjs2>"
        )
    endif()
    set_property(TARGET aether_krkr2_runtime
        PROPERTY LINK_LIBRARY_OVERRIDE_krkr2plugin WHOLE_ARCHIVE)
endif()

if(BUILD_GPU_BRIDGE)
    target_compile_definitions(aether_krkr2_runtime PRIVATE
        KRKR_ENABLE_GPU_BRIDGE=1)
endif()

# Private runtime extensions contribute sources that compile against
# krkr2core/krkr2plugin, so they extend the runtime glue instead of the
# engine_api dispatch target. Mirror the build gates that used to live in
# engine_api so krkr2_legacy_services.cpp declares exactly the registration
# symbols the extension objects provide.
if(AETHERKIRI_STANDALONE_CATSYSTEM2 AND
   (NOT AetherInternal_FOUND OR NOT AETHERINTERNAL_PACKAGE_API_VERSION EQUAL 9 OR
    NOT COMMAND aetherinternal_extend_catsystem2))
    message(FATAL_ERROR "AetherInternal does not provide the required CatSystem2 build contract")
endif()

if((AETHERKIRI_INTERNAL_ENABLED OR AETHERKIRI_STANDALONE_CATSYSTEM2) AND
   COMMAND aetherinternal_extend_catsystem2)
    block(SCOPE_FOR VARIABLES)
        # The pinned extension recognizes the lowercase SDK name during selection.
        if(AETHERKIRI_STANDALONE_CATSYSTEM2 AND
           AETHERKIRI_STANDALONE_EMOTE_SLICE STREQUAL "ios/x86_64-simulator")
            set(CMAKE_OSX_SYSROOT "iphonesimulator")
        endif()
        aetherinternal_extend_catsystem2(aether_krkr2_runtime)
    endblock()
    target_compile_definitions(aether_krkr2_runtime PRIVATE
        AETHERKIRI_INTERNAL_CATSYSTEM2=1)
endif()

if(AETHERKIRI_STANDALONE_ARTEMIS AND
   (NOT AetherInternal_FOUND OR NOT AETHERINTERNAL_PACKAGE_API_VERSION EQUAL 9 OR
    NOT COMMAND aetherinternal_extend_artemis))
    message(FATAL_ERROR "AetherInternal does not provide the required Artemis build contract")
endif()

block(SCOPE_FOR VARIABLES)
    if(AETHERKIRI_STANDALONE_ARTEMIS AND IOS)
        string(TOLOWER "${CMAKE_OSX_SYSROOT}" artemis_ios_sdk)
        if(artemis_ios_sdk MATCHES "iphonesimulator")
            # Both pinned extensions classify the SDK by its lowercase name.
            set(CMAKE_OSX_SYSROOT "iphonesimulator")
        endif()
    endif()

    # The Artemis provider links the official E-mote adapter where it is
    # available. Its Cubism adapter calls the existing KiriKiri Live2D bridge.
    if(AETHERKIRI_STANDALONE_ARTEMIS AND NOT AETHERKIRI_INTERNAL_ENABLED AND NOT BUILD_GPU_BRIDGE AND
       EXISTS "${AETHERINTERNAL_CUBISM_ROOT}/Core" AND EXISTS "${AETHERINTERNAL_CUBISM_ROOT}/Framework")
        if(NOT AETHERINTERNAL_REQUIRED_LIVE2D_HOST_API_VERSION EQUAL AETHERKIRI_LIVE2D_HOST_API_VERSION OR
           NOT COMMAND aetherinternal_extend_live2d)
            message(FATAL_ERROR "AetherInternal does not provide the required Live2D build contract")
        endif()
        get_target_property(krkr2plugin_sources krkr2plugin SOURCES)
        list(REMOVE_ITEM krkr2plugin_sources krkrlive2d_stub.cpp)
        set_property(TARGET krkr2plugin PROPERTY SOURCES "${krkr2plugin_sources}")
        aetherinternal_extend_live2d(krkr2plugin)
    endif()

    if((AETHERKIRI_INTERNAL_ENABLED OR AETHERKIRI_STANDALONE_ARTEMIS) AND
       COMMAND aetherinternal_extend_artemis)
        aetherinternal_extend_artemis(aether_krkr2_runtime)
        if(AETHERKIRI_ENABLE_ARTEMIS_RUNTIME)
            target_sources(aether_krkr2_runtime PRIVATE src/artemis_save_bank.cpp)
            target_include_directories(aether_krkr2_runtime PRIVATE
                "${AETHERINTERNAL_ARTEMIS_SOURCE_ROOT}"
                "${CMAKE_SOURCE_DIR}/bridge/native_host/include"
                "${CMAKE_SOURCE_DIR}/bridge/native_host/src")
            target_compile_definitions(aether_krkr2_runtime PUBLIC AETHERKIRI_WITH_ARTEMIS_SAVE_BANK=1)
        endif()
        target_compile_definitions(aether_krkr2_runtime PRIVATE
            AETHERKIRI_INTERNAL_ARTEMIS=1)
    endif()
    if(BUILD_NATIVE_HOST_ANDROID_ARTEMIS_GLES)
        set(_artemis_provider "${AETHERINTERNAL_ARTEMIS_SOURCE_ROOT}/provider/ArtemisRuntimeProvider.cpp")
        set(_cubism_renderer "${AETHERINTERNAL_LIVE2D_SOURCE_ROOT}/krkrlive2d_godot.cpp")
        get_target_property(_cubism_sources krkr2plugin SOURCES)
        if(NOT _cubism_renderer IN_LIST _cubism_sources)
            message(FATAL_ERROR "Flutter Android Artemis GLES requires the pinned Cubism renderer")
        endif()
        # Intercept only the pinned provider's registration call. The engine
        # still selects the provider using the original probes and priorities.
        set_property(SOURCE "${_artemis_provider}" APPEND PROPERTY COMPILE_DEFINITIONS
            engine_register_runtime_provider=aether_android_register_artemis_provider)
        set_property(SOURCE "${_cubism_renderer}" TARGET_DIRECTORY krkr2plugin APPEND PROPERTY COMPILE_DEFINITIONS
            TVPGodotGpuBridgeGet=TVPAndroidArtemisCubismGpuBridgeGet)
    endif()
endblock()

# The AetherInternal extension functions above run find_package(OpenAL) in
# this scope, creating a scope-local OpenAL::OpenAL copy. Sanitize its raw
# -Wl,-framework items: this glue is linked by the mixed C++/Swift Godot
# extension whose final link is driven by swiftc (rejects the -Wl spelling).
aetherkiri_sanitize_openal_link()

if(APPLE)
    # The FFMPEG dependency lists appended by the extension functions carry a
    # bare "-pthread" driver flag; macOS pthreads live in libSystem and the
    # swiftc-driven extension link rejects the flag. Drop it from the glue's
    # static-consumer interface.
    get_target_property(_krkr2_runtime_interface aether_krkr2_runtime
        INTERFACE_LINK_LIBRARIES)
    if(_krkr2_runtime_interface)
        list(REMOVE_ITEM _krkr2_runtime_interface "$<LINK_ONLY:-pthread>")
        set_target_properties(aether_krkr2_runtime PROPERTIES
            INTERFACE_LINK_LIBRARIES "${_krkr2_runtime_interface}")
    endif()
endif()

if(TARGET aetherinternal_artemis_lua)
    set(AETHERKIRI_ARTEMIS_LUA_PREFIX_HEADER
        "${CMAKE_CURRENT_SOURCE_DIR}/src/artemis_lua_symbol_prefix.h")
    if(MSVC)
        target_compile_options(aetherinternal_artemis_lua PRIVATE
            "/FI${AETHERKIRI_ARTEMIS_LUA_PREFIX_HEADER}")
        target_compile_options(aether_krkr2_runtime PRIVATE
            "/FI${AETHERKIRI_ARTEMIS_LUA_PREFIX_HEADER}")
    else()
        target_compile_options(aetherinternal_artemis_lua PRIVATE
            -include "${AETHERKIRI_ARTEMIS_LUA_PREFIX_HEADER}")
        target_compile_options(aether_krkr2_runtime PRIVATE
            -include "${AETHERKIRI_ARTEMIS_LUA_PREFIX_HEADER}")
    endif()
endif()

# On Android, link system platform libraries (JNI bridge, logging, dlopen).
if(ANDROID)
    target_link_libraries(aether_krkr2_runtime PRIVATE log android dl)
endif()
