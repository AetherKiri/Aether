cmake_minimum_required(VERSION 3.16)

project(engine_api LANGUAGES C CXX)

set(ENGINE_API_COMMON_SOURCES
    src/engine_api_dispatch.cpp
    src/engine_api_crash_capture.cpp
    src/engine_runtime_provider.cpp
    src/TextTransform.cpp
)

if(ANDROID)
    # The Godot Android host loads engine_api.so directly through the JNI
    # bridge: JNI_OnLoad and the Java_org_github_krkr2_aetherkiri native
    # methods stay in this library even though the KiriKiri runtime itself is
    # linked on the Godot extension side (Phase 2d link flip). The bridge is
    # host-only and carries no krkr2core dependency.
    list(APPEND ENGINE_API_COMMON_SOURCES src/android_jni_bridge.cpp)
endif()

if(IOS OR WEB OR EMSCRIPTEN)
    add_library(engine_api STATIC ${ENGINE_API_COMMON_SOURCES})
else()
    # On Android, the JNI entry point (JNI_OnLoad, Surface bridge) lives in
    # the KiriKiri runtime glue archive and lands in engine_api.so through
    # the aether_krkr2_runtime link, so System.loadLibrary("engine_api")
    # still triggers JNI_OnLoad and registers JNI native methods.
    add_library(engine_api SHARED ${ENGINE_API_COMMON_SOURCES})
endif()

target_compile_features(engine_api PRIVATE cxx_std_17)

if(WEB OR EMSCRIPTEN)
    # Web links this static API into the side module and exports its C ABI.
    target_compile_definitions(engine_api PRIVATE ENGINE_API_EXPORT_SYMBOLS)
elseif(IOS)
    # The iOS hosts consume the API through their static linkage.
    # Keep it out of the final Mach-O dynamic export surface.
    set_target_properties(engine_api PROPERTIES
        C_VISIBILITY_PRESET hidden
        CXX_VISIBILITY_PRESET hidden
        VISIBILITY_INLINES_HIDDEN YES
    )
else()
    target_compile_definitions(engine_api PRIVATE ENGINE_API_BUILD_SHARED)
endif()
if((_flutter_exhibit OR (BUILD_FLUTTER_ANDROID_HOST AND _standalone_softpal)) AND
   NOT BUILD_GODOT_EXTENSION)
    target_compile_definitions(engine_api PRIVATE ENGINE_API_FLUTTER_PROVIDER_MEDIA)
endif()
target_include_directories(engine_api
    PUBLIC
        ${CMAKE_CURRENT_SOURCE_DIR}/include
    PRIVATE
        ${CMAKE_CURRENT_SOURCE_DIR}/src
)

find_package(spdlog CONFIG REQUIRED)
target_link_libraries(engine_api PRIVATE spdlog::spdlog)

if(AETHERKIRI_INTERNAL_ENABLED AND COMMAND aetherinternal_extend_text_translation)
    aetherinternal_extend_text_translation(engine_api)
endif()

# The KiriKiri runtime glue (aether_krkr2_runtime) is linked by the Godot
# extension host, which installs the legacy services table through
# engine_install_legacy_services() before the first engine_create call.
# engine_api itself stays free of any KiriKiri linkage; hosts without the
# glue simply get ENGINE_RESULT_NOT_SUPPORTED from the built-in "kirikiri"
# backend.

set_target_properties(engine_api PROPERTIES
    OUTPUT_NAME "engine_api"
)

aetherkiri_limit_runtime_exports(engine_api ENGINE_API)

if(LINUX)
    # Linux exports bundle the engine and its vcpkg runtime libraries beside
    # the GDExtension. Keep the loader path relative to that bundle.
    set_target_properties(engine_api PROPERTIES
        BUILD_WITH_INSTALL_RPATH TRUE
        INSTALL_RPATH "$ORIGIN"
    )
endif()

# On Android, link system platform libs.
if(ANDROID)
    target_link_libraries(engine_api PRIVATE log android dl)
endif()

if(WIN32)
    target_link_libraries(engine_api PRIVATE dbghelp)
    if(BUILD_FLUTTER_WINDOWS_HOST)
        target_compile_definitions(engine_api PRIVATE AETHER_ENGINE_SESSION_PROVIDER_LOG)
    endif()
    if(BUILD_GODOT_EXTENSION)
        # An implementation-only API change may not relink the extension. Stage
        # this DLL from its own target so Godot never loads the previous build.
        # TARGET POST_BUILD must be declared where engine_api is created.
        string(TOLOWER "${CMAKE_BUILD_TYPE}" _engine_api_windows_config_dir)
        if(NOT _engine_api_windows_config_dir)
            set(_engine_api_windows_config_dir "$<LOWER_CASE:$<CONFIG>>")
        endif()
        set(_engine_api_windows_stage_dir
            "${CMAKE_SOURCE_DIR}/apps/godot_app/bin/windows/${_engine_api_windows_config_dir}")
        add_custom_command(TARGET engine_api POST_BUILD
            COMMAND ${CMAKE_COMMAND} -E make_directory
                "${_engine_api_windows_stage_dir}"
            COMMAND ${CMAKE_COMMAND} -E copy_if_different
                "$<TARGET_FILE:engine_api>"
                "${_engine_api_windows_stage_dir}/engine_api.dll"
            VERBATIM)
    endif()
endif()
