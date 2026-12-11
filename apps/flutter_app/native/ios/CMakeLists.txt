find_package(nlohmann_json CONFIG REQUIRED)

add_library(AetherFlutterNative SHARED game_import.cpp)
target_compile_features(AetherFlutterNative PRIVATE cxx_std_17)
target_link_libraries(AetherFlutterNative PRIVATE aether_native_host nlohmann_json::nlohmann_json)
target_link_options(AetherFlutterNative PRIVATE
    "LINKER:-exported_symbol,_aether_ios_inspect_game"
    "LINKER:-exported_symbol,_aether_ios_inspect_library_game"
    "LINKER:-exported_symbol,_aether_ios_inspect_game_with_startup_script"
    "LINKER:-exported_symbol,_aether_ios_launch_file_options"
    "LINKER:-exported_symbol,_aether_ios_validate_launch_file"
    "LINKER:-exported_symbol,_aether_ios_prepare_qlie_saves"
    "LINKER:-exported_symbol,_aether_ios_cover_preview"
    "LINKER:-exported_symbol,_aether_ios_read_cover_image"
    "LINKER:-exported_symbol,_aether_ios_save_cover"
    "LINKER:-exported_symbol,_aether_ios_save_cover_image"
    "LINKER:-exported_symbol,_aether_ios_clear_cover"
    "LINKER:-exported_symbol,_aether_ios_game_text"
    "LINKER:-exported_symbol,_aether_ios_game_text_for_runtime"
    "LINKER:-exported_symbol,_aether_ios_game_text_in_library"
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
        aether_runtime_playback_open_library_game aether_runtime_playback_open_game_with_startup_script
        aether_runtime_playback_set_kirikiri_plugin_load_mode
        aether_runtime_playback_tick aether_runtime_playback_set_paused
        aether_runtime_playback_input aether_runtime_playback_read_frame aether_runtime_playback_error
        aether_runtime_playback_get_text_input aether_runtime_playback_edit_text
        aether_runtime_playback_xsystem_modifier
        aether_runtime_playback_copy_metal_frame aether_runtime_playback_copy_siglus_metal_frame
        aether_runtime_playback_configure_apple_frame_output
        aether_runtime_playback_set_frame_enhancement aether_runtime_playback_frame_enhancement_requested
        aether_runtime_playback_metal_enhancement_active
        aether_runtime_playback_poll_platform_request aether_runtime_playback_submit_platform_response
        aether_runtime_playback_launch_info aether_runtime_playback_game_scaling
        aether_runtime_playback_set_output_resolution
        aether_runtime_playback_set_output_sampling aether_runtime_playback_output_sampling
        aether_runtime_playback_output_size aether_frame_output_blit
        aether_runtime_playback_set_output_viewport aether_runtime_playback_output_plan
        aether_frame_output_renderer_create aether_frame_output_renderer_destroy aether_frame_output_render
        aether_frame_output_apple_renderer_create aether_frame_output_apple_renderer_destroy
        aether_frame_output_apple_render aether_frame_output_apple_has_enhancement
        aether_frame_output_apple_enhancement_active aether_frame_output_apple_enhancement_capabilities_json
        aether_game_render_scaling aether_game_render_read_settings
        aether_game_render_read_settings_json aether_game_render_free_json
        aether_game_cards_read_json aether_game_cards_validate_entry_json aether_game_cards_free_json
        aether_xsystem_mods_available aether_xsystem_mods_run aether_xsystem_mods_free
        aether_runtime_cache_measure aether_runtime_cache_clear
        aether_runtime_cache_measure_game aether_runtime_cache_clear_game)
    target_link_options(AetherFlutterNative PRIVATE "LINKER:-u,_${symbol}" "LINKER:-exported_symbol,_${symbol}")
endforeach()
if(BUILD_NATIVE_HOST_ARCHIVE_IMPORT)
    target_compile_definitions(AetherFlutterNative PRIVATE AETHER_FLUTTER_IOS_SAVE_SYNC)
    foreach(symbol IN ITEMS aether_archive_job_create aether_archive_job_destroy
            aether_archive_job_progress aether_archive_job_cancel aether_archive_job_inspect
            aether_archive_job_extract aether_archive_job_extract_to aether_archive_free_result
            aether_save_exchange aether_save_exchange_with_library aether_save_exchange_free
            aether_save_exchange_ios_game aether_save_sync_route_ios_game aether_save_sync_route_ios_dedicated_game
            aether_runtime_playback_open_ios_game aether_runtime_playback_uses_artemis
            aether_recover_minori_legacy_saves
            aether_tyrano_prepare_launch aether_tyrano_prepare_launch_with_job aether_tyrano_launch_job_create
            aether_tyrano_launch_job_destroy aether_tyrano_launch_job_cancel aether_tyrano_launch_job_progress
            aether_tyrano_open_in_view aether_tyrano_close
            aether_tyrano_pause aether_tyrano_input aether_tyrano_poll aether_tyrano_free_string
            aether_renpy_flutter_available aether_renpy_prepare_launch
            aether_renpy_native_open aether_renpy_native_step aether_renpy_native_input
            aether_renpy_native_close aether_renpy_native_pause
            aether_renpy_native_is_embedded aether_renpy_native_rect)
        target_link_options(AetherFlutterNative PRIVATE "LINKER:-u,_${symbol}" "LINKER:-exported_symbol,_${symbol}")
    endforeach()
    target_compile_definitions(AetherFlutterNative PRIVATE AETHER_FLUTTER_HAS_TYRANO=1 AETHER_FLUTTER_HAS_RENPY=1)
endif()
if(BUILD_NATIVE_HOST_MOVIES)
    foreach(symbol IN ITEMS aether_video_session_create aether_video_session_destroy
            aether_video_session_open aether_video_session_tick aether_video_session_set_paused
            aether_video_session_set_rate aether_video_session_rate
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
    BUILD_WITH_INSTALL_RPATH TRUE
    INSTALL_RPATH "@loader_path/.."
    CXX_VISIBILITY_PRESET hidden
    VISIBILITY_INLINES_HIDDEN YES
)
