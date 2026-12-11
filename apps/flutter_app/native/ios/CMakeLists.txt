find_package(nlohmann_json CONFIG REQUIRED)

add_library(AetherFlutterNative SHARED game_import.cpp)
target_compile_features(AetherFlutterNative PRIVATE cxx_std_17)
target_link_libraries(AetherFlutterNative PRIVATE aether_native_host nlohmann_json::nlohmann_json)
target_link_options(AetherFlutterNative PRIVATE
    "LINKER:-exported_symbol,_aether_ios_inspect_game"
    "LINKER:-exported_symbol,_aether_ios_launch_file_options"
    "LINKER:-exported_symbol,_aether_ios_validate_launch_file"
    "LINKER:-exported_symbol,_aether_ios_cover_preview"
    "LINKER:-exported_symbol,_aether_ios_read_cover_image"
    "LINKER:-exported_symbol,_aether_ios_save_cover"
    "LINKER:-exported_symbol,_aether_ios_save_cover_image"
    "LINKER:-exported_symbol,_aether_ios_clear_cover"
    "LINKER:-exported_symbol,_aether_ios_game_text"
    "LINKER:-exported_symbol,_aether_ios_free_import"
    "LINKER:-u,_aether_video_catalog"
    "LINKER:-u,_aether_flash_catalog"
    "LINKER:-u,_aether_video_catalog_free"
    "LINKER:-exported_symbol,_aether_video_catalog"
    "LINKER:-exported_symbol,_aether_flash_catalog"
    "LINKER:-exported_symbol,_aether_video_catalog_free"
)
foreach(symbol IN ITEMS aether_runtime_playback_provider_count aether_runtime_playback_provider_at
        aether_runtime_playback_create aether_runtime_playback_destroy aether_runtime_playback_close
        aether_runtime_playback_open aether_runtime_playback_open_with_library
        aether_runtime_playback_tick aether_runtime_playback_set_paused
        aether_runtime_playback_input aether_runtime_playback_read_frame aether_runtime_playback_error
        aether_runtime_playback_poll_platform_request aether_runtime_playback_submit_platform_response
        aether_runtime_playback_launch_info
        aether_runtime_cache_measure aether_runtime_cache_clear
        aether_runtime_cache_measure_game aether_runtime_cache_clear_game)
    target_link_options(AetherFlutterNative PRIVATE "LINKER:-u,_${symbol}" "LINKER:-exported_symbol,_${symbol}")
endforeach()
if(BUILD_NATIVE_HOST_ARCHIVE_IMPORT)
    foreach(symbol IN ITEMS aether_archive_job_create aether_archive_job_destroy
            aether_archive_job_progress aether_archive_job_cancel aether_archive_job_inspect
            aether_archive_job_extract aether_archive_free_result
            aether_save_exchange aether_save_exchange_free)
        target_link_options(AetherFlutterNative PRIVATE "LINKER:-u,_${symbol}" "LINKER:-exported_symbol,_${symbol}")
    endforeach()
endif()
if(BUILD_NATIVE_HOST_MOVIES)
    foreach(symbol IN ITEMS aether_video_session_create aether_video_session_destroy
            aether_video_session_open aether_video_session_tick aether_video_session_set_paused
            aether_video_session_seek aether_video_session_state aether_video_session_frame aether_video_session_error
            aether_video_session_subtitle_tracks aether_video_session_selected_subtitle
            aether_video_session_select_subtitle aether_video_session_subtitle_text)
        target_link_options(AetherFlutterNative PRIVATE "LINKER:-u,_${symbol}" "LINKER:-exported_symbol,_${symbol}")
    endforeach()
endif()
if(BUILD_NATIVE_HOST_FLASH)
    target_link_libraries(AetherFlutterNative PRIVATE aether_flash_session)
    foreach(symbol IN ITEMS aether_flash_session_create aether_flash_session_destroy
            aether_flash_session_open aether_flash_session_tick aether_flash_session_set_paused
            aether_flash_session_input aether_flash_session_audio aether_flash_session_frame
            aether_flash_session_error)
        target_link_options(AetherFlutterNative PRIVATE "LINKER:-u,_${symbol}" "LINKER:-exported_symbol,_${symbol}")
    endforeach()
endif()
set_target_properties(AetherFlutterNative PROPERTIES
    FRAMEWORK TRUE
    MACOSX_FRAMEWORK_IDENTIFIER org.github.krkr2.aetherFlutterNative
    CXX_VISIBILITY_PRESET hidden
    VISIBILITY_INLINES_HIDDEN YES
)
