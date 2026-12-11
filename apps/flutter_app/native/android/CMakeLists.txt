if(TARGET aether_systemnnn_runtime AND NOT BUILD_NATIVE_HOST_MOVIES)
    message(FATAL_ERROR "Flutter Android SystemNNN requires BUILD_NATIVE_HOST_MOVIES for script playback")
endif()
if(TARGET aetherkiri_wa2_runtime AND
   (NOT BUILD_NATIVE_HOST_PROVIDER_MEDIA OR NOT BUILD_NATIVE_HOST_ARCHIVE_IMPORT))
    message(FATAL_ERROR "Flutter Android WA2 requires provider media and save support")
endif()
if(TARGET aether_minori_runtime AND NOT BUILD_NATIVE_HOST_PROVIDER_MEDIA)
    message(FATAL_ERROR "Flutter Android Minori requires provider media and presentation support")
endif()
if(TARGET aether_exhibit_provider AND NOT BUILD_NATIVE_HOST_MOVIES)
    message(FATAL_ERROR "Flutter Android ExHIBIT requires BUILD_NATIVE_HOST_MOVIES for script playback")
endif()

add_library(aether_flutter_android SHARED runtime_jni.cpp frame_gpu.cpp video_jni.cpp "${CMAKE_SOURCE_DIR}/bridge/native_host/src/tyrano_asar.cpp")
target_compile_features(aether_flutter_android PRIVATE cxx_std_17)
target_link_libraries(aether_flutter_android PRIVATE aether_native_host android EGL GLESv3 log)
if(COMMAND aetherinternal_extend_neural_frame_effects OR COMMAND aetherinternal_extend_native_frame_effects)
    if(COMMAND aetherinternal_extend_neural_frame_effects)
        aetherinternal_extend_neural_frame_effects(aether_flutter_android)
    else()
        aetherinternal_extend_native_frame_effects(aether_flutter_android)
    endif()
    target_sources(aether_flutter_android PRIVATE frame_effects.cpp)
    target_compile_definitions(aether_flutter_android PRIVATE AETHER_FLUTTER_ANDROID_FRAME_EFFECTS)
endif()
if(BUILD_NATIVE_HOST_MOVIES)
    target_compile_definitions(aether_flutter_android PRIVATE AETHER_FLUTTER_ANDROID_VIDEO)
endif()
if(BUILD_NATIVE_HOST_ARCHIVE_IMPORT)
    target_compile_definitions(aether_flutter_android PRIVATE AETHER_FLUTTER_ANDROID_SAVE_ARCHIVES)
    set(_save_notices assets/licenses/save-archives)
    install(FILES "${CMAKE_SOURCE_DIR}/packages/AetherUnzip/LICENSE"
        DESTINATION "${_save_notices}" RENAME AetherUnzip.txt COMPONENT FlutterAndroid)
    foreach(_port IN ITEMS brotli bzip2 libarchive libiconv liblzma lz4 openssl zlib zstd)
        install(FILES "${VCPKG_INSTALLED_DIR}/${VCPKG_TARGET_TRIPLET}/share/${_port}/copyright"
            DESTINATION "${_save_notices}/vcpkg" RENAME "${_port}.txt" COMPONENT FlutterAndroid)
    endforeach()
else()
    target_sources(aether_flutter_android PRIVATE "${CMAKE_SOURCE_DIR}/bridge/native_host/src/save_locations.cpp")
    target_compile_definitions(aether_flutter_android PRIVATE AETHER_NATIVE_HOST_GAME_TEXT)
    target_link_libraries(aether_flutter_android PRIVATE aether_game_text_settings)
    target_include_directories(aether_flutter_android PRIVATE "${CMAKE_SOURCE_DIR}/bridge/game_detection/src")
endif()
find_package(nlohmann_json CONFIG REQUIRED)
set(OPENSSL_USE_STATIC_LIBS TRUE)
find_package(OpenSSL REQUIRED)
target_link_libraries(aether_flutter_android PRIVATE nlohmann_json::nlohmann_json OpenSSL::Crypto)
target_link_options(aether_flutter_android PRIVATE "LINKER:--exclude-libs,libcrypto.a")
target_include_directories(aether_flutter_android PRIVATE
    "${CMAKE_SOURCE_DIR}/bridge/native_host/src" "${CMAKE_SOURCE_DIR}/bridge/archive_import")
set_target_properties(aether_flutter_android PROPERTIES
    CXX_VISIBILITY_PRESET hidden
    VISIBILITY_INLINES_HIDDEN YES)
if(AETHERKIRI_STANDALONE_QLIE)
    foreach(_port IN ITEMS boost-locale brotli bzip2 ffmpeg fmt freetype libiconv libjpeg-turbo
                           liblzma libogg libpng libvorbis openal-soft openssl spdlog zlib)
        install(FILES "${VCPKG_INSTALLED_DIR}/${VCPKG_TARGET_TRIPLET}/share/${_port}/copyright"
            DESTINATION "assets/licenses/qlie/vcpkg" RENAME "${_port}.txt" COMPONENT FlutterAndroid)
    endforeach()
endif()
if(TARGET aether_siglus_runtime)
    target_compile_definitions(aether_flutter_android PRIVATE AETHER_FLUTTER_ANDROID_SIGLUS)
endif()
if(TARGET aether_rfvp_runtime)
    target_compile_definitions(aether_flutter_android PRIVATE AETHER_FLUTTER_ANDROID_RFVP)
    target_link_libraries(aether_flutter_android PRIVATE aether_rfvp_runtime)
    install(TARGETS aether_rfvp_runtime LIBRARY DESTINATION "${ANDROID_ABI}" COMPONENT FlutterAndroid)
    install(DIRECTORY "${CMAKE_BINARY_DIR}/flutter-android-provider-licenses/rfvp/"
        DESTINATION "assets/licenses/rfvp" COMPONENT FlutterAndroid)
endif()
if(_standalone_softpal AND NOT BUILD_NATIVE_HOST_MOVIES)
    message(FATAL_ERROR "Flutter Android SoftPal requires native movie playback")
endif()

install(TARGETS aether_flutter_android aether_native_host engine_api
    LIBRARY DESTINATION "${ANDROID_ABI}" COMPONENT FlutterAndroid)
if(TARGET aether_advhd_runtime OR TARGET aether_bgi_runtime OR TARGET aether_escude_runtime OR TARGET aether_yuris_runtime OR
   AETHERKIRI_STANDALONE_CATSYSTEM2)
    set(_apultra "${AETHERKIRI_INTERNAL_DIR}/src/yuris_runtime/third_party/apultra")
    file(READ "${_apultra}/expand.h" _apultra_header LIMIT 4096)
    string(REGEX MATCH "^/[*][^*]*([*][^/][^*]*)*[*]/" _apultra_notice "${_apultra_header}")
    if(NOT _apultra_notice MATCHES "Copyright [(]C[)] 2019 Emmanuel Marty")
        message(FATAL_ERROR "Could not find the pinned aPultra decompressor license")
    endif()
    file(WRITE "${CMAKE_CURRENT_BINARY_DIR}/apultra-license.txt" "${_apultra_notice}\n")
endif()
if(TARGET aether_advhd_runtime)
    set(_advhd_notices assets/licenses/advhd)
    set(_advhd_third_party "${AETHERKIRI_INTERNAL_DIR}/third_party")
    file(READ "${_advhd_third_party}/lua53/src/lua.h" _advhd_lua53_header)
    string(REGEX MATCH "Copyright [(]C[)] 1994-2020 Lua[.]org, PUC-Rio[.].*DEALINGS IN THE SOFTWARE[.]"
        _advhd_lua53_notice "${_advhd_lua53_header}")
    if(NOT _advhd_lua53_notice)
        message(FATAL_ERROR "Could not find the pinned Lua 5.3 license")
    endif()
    file(WRITE "${CMAKE_CURRENT_BINARY_DIR}/lua53-license.txt" "${_advhd_lua53_notice}\n")
    install(FILES "${CMAKE_CURRENT_BINARY_DIR}/lua53-license.txt"
        DESTINATION "${_advhd_notices}" RENAME Lua53.txt COMPONENT FlutterAndroid)
    install(FILES "${_advhd_third_party}/lua/COPYRIGHT"
        DESTINATION "${_advhd_notices}" RENAME Lua51.txt COMPONENT FlutterAndroid)
    install(FILES "${CMAKE_CURRENT_BINARY_DIR}/apultra-license.txt"
        DESTINATION "${_advhd_notices}" RENAME aPultra.txt COMPONENT FlutterAndroid)
    foreach(_port IN ITEMS boost-locale ffmpeg freetype libflac libiconv libjpeg-turbo liblzma libogg
                           libpng libsndfile libvorbis lua mpg123 openal-soft openssl opus sdl2 sdl2-mixer spdlog zlib zstd)
        install(FILES "${VCPKG_INSTALLED_DIR}/${VCPKG_TARGET_TRIPLET}/share/${_port}/copyright"
            DESTINATION "${_advhd_notices}/vcpkg" RENAME "${_port}.txt" COMPONENT FlutterAndroid)
    endforeach()
endif()
foreach(_provider IN ITEMS bgi kaguya systemc escude yuris)
    if(TARGET aether_${_provider}_runtime)
        if(NOT BUILD_NATIVE_HOST_ARCHIVE_IMPORT)
            message(FATAL_ERROR "Flutter Android ${_provider} requires the common game-local save archive support")
        endif()
        set(_notices "assets/licenses/${_provider}")
        if(_provider STREQUAL "bgi" OR _provider STREQUAL "escude" OR _provider STREQUAL "yuris")
            install(FILES "${CMAKE_CURRENT_BINARY_DIR}/apultra-license.txt"
                DESTINATION "${_notices}" RENAME aPultra.txt COMPONENT FlutterAndroid)
        endif()
        install(FILES "${CMAKE_SOURCE_DIR}/packages/AetherUnzip/LICENSE"
            DESTINATION "${_notices}" RENAME AetherUnzip.txt COMPONENT FlutterAndroid)
        set(_ports boost-locale brotli bzip2 ffmpeg fmt freetype libarchive libiconv liblzma
                   libogg libpng libvorbis lua lz4 mpg123 openal-soft openssl sdl2 sdl2-mixer zlib zstd)
        if(_provider STREQUAL "systemc")
            list(APPEND _ports libjpeg-turbo libspng wavpack)
        elseif(_provider STREQUAL "escude")
            list(APPEND _ports oniguruma)
        elseif(_provider STREQUAL "yuris")
            list(APPEND _ports libjpeg-turbo)
        endif()
        foreach(_port IN LISTS _ports)
            install(FILES "${VCPKG_INSTALLED_DIR}/${VCPKG_TARGET_TRIPLET}/share/${_port}/copyright"
                DESTINATION "${_notices}/vcpkg" RENAME "${_port}.txt" COMPONENT FlutterAndroid)
        endforeach()
    endif()
endforeach()
if(AETHERKIRI_STANDALONE_CATSYSTEM2)
    if(NOT BUILD_NATIVE_HOST_ARCHIVE_IMPORT)
        message(FATAL_ERROR "Flutter Android CatSystem2 requires the common game-local save archive support")
    endif()
    set(_catsystem2_notices assets/licenses/catsystem2)
    install(FILES "${CMAKE_CURRENT_BINARY_DIR}/apultra-license.txt"
        DESTINATION "${_catsystem2_notices}" RENAME aPultra.txt COMPONENT FlutterAndroid)
    install(FILES "${CMAKE_SOURCE_DIR}/packages/AetherUnzip/LICENSE"
        DESTINATION "${_catsystem2_notices}" RENAME AetherUnzip.txt COMPONENT FlutterAndroid)
    install(FILES "${AETHERKIRI_KRKR_DIR}/LICENSE"
        DESTINATION "${_catsystem2_notices}" RENAME AetherKrkr.txt COMPONENT FlutterAndroid)
    foreach(_port IN ITEMS boost-locale brotli bzip2 ffmpeg fmt freetype libarchive libiconv libjpeg-turbo
                           liblzma libogg libpng libvorbis lz4 nlohmann-json openal-soft openssl tinyxml2 zlib zstd)
        install(FILES "${VCPKG_INSTALLED_DIR}/${VCPKG_TARGET_TRIPLET}/share/${_port}/copyright"
            DESTINATION "${_catsystem2_notices}/vcpkg" RENAME "${_port}.txt" COMPONENT FlutterAndroid)
    endforeach()
endif()
if(AETHERKIRI_STANDALONE_ARTEMIS)
    target_compile_definitions(aether_flutter_android PRIVATE AETHER_FLUTTER_ANDROID_ARTEMIS)
    if(NOT BUILD_NATIVE_HOST_ARCHIVE_IMPORT)
        message(FATAL_ERROR "Flutter Android Artemis requires the common game-local save archive support")
    endif()
    set(_artemis_notices assets/licenses/artemis)
    set(_artemis_third_party "${AETHERKIRI_INTERNAL_DIR}/third_party")
    file(READ "${_artemis_third_party}/pluto/pluto.c" _pluto_source LIMIT 2048)
    string(REGEX MATCH "/[*] Pluto - Heavy-duty persistence[^*]*([*][^/][^*]*)*[*]/"
        _pluto_notice "${_pluto_source}")
    if(NOT _pluto_notice MATCHES "Ben Sunshine-Hill")
        message(FATAL_ERROR "Could not find the pinned Pluto license")
    endif()
    file(WRITE "${CMAKE_CURRENT_BINARY_DIR}/pluto-license.txt" "${_pluto_notice}\n")
    install(FILES "${CMAKE_CURRENT_BINARY_DIR}/pluto-license.txt"
        DESTINATION "${_artemis_notices}" RENAME Pluto.txt COMPONENT FlutterAndroid)
    install(FILES "${_artemis_third_party}/lua/COPYRIGHT"
        DESTINATION "${_artemis_notices}" RENAME Lua.txt COMPONENT FlutterAndroid)
    install(FILES "${_artemis_third_party}/cubism/Framework/LICENSE.md"
                  "${_artemis_third_party}/cubism/Framework/NOTICE.md"
        DESTINATION "${_artemis_notices}/cubism" COMPONENT FlutterAndroid)
    install(FILES "${CMAKE_SOURCE_DIR}/packages/AetherUnzip/LICENSE"
        DESTINATION "${_artemis_notices}" RENAME AetherUnzip.txt COMPONENT FlutterAndroid)
    install(FILES "${AETHERKIRI_KRKR_DIR}/LICENSE"
        DESTINATION "${_artemis_notices}" RENAME AetherKrkr.txt COMPONENT FlutterAndroid)
    foreach(_port IN ITEMS boost-locale brotli bzip2 curl ffmpeg fmt freetype libarchive libiconv
                           libjpeg-turbo liblzma libogg libpng libvorbis lz4 openal-soft openssl
                           spdlog zlib zstd)
        install(FILES "${VCPKG_INSTALLED_DIR}/${VCPKG_TARGET_TRIPLET}/share/${_port}/copyright"
            DESTINATION "${_artemis_notices}/vcpkg" RENAME "${_port}.txt" COMPONENT FlutterAndroid)
    endforeach()
endif()
if(TARGET aether_mages_gles)
    if(NOT BUILD_NATIVE_HOST_ARCHIVE_IMPORT)
        message(FATAL_ERROR "Flutter Android MAGES requires the common game-local save archive support")
    endif()
    target_compile_definitions(aether_flutter_android PRIVATE AETHER_FLUTTER_ANDROID_MAGES)
    set(_mages_notices assets/licenses/mages)
    install(FILES "${AETHERKIRI_MAGES_DIR}/LICENSE" "${AETHERKIRI_MAGES_DIR}/THIRDPARTY.md"
        DESTINATION "${_mages_notices}" COMPONENT FlutterAndroid)
    install(FILES "${AETHERKIRI_KRKR_DIR}/LICENSE"
        DESTINATION "${_mages_notices}" RENAME AetherKrkr.txt COMPONENT FlutterAndroid)
    install(FILES "${CMAKE_SOURCE_DIR}/packages/AetherUnzip/LICENSE"
        DESTINATION "${_mages_notices}" RENAME AetherUnzip.txt COMPONENT FlutterAndroid)
    foreach(_dep IN ITEMS atrac9 magic_enum)
        get_target_property(_source ${_dep} SOURCE_DIR)
        install(FILES "${_source}/LICENSE"
            DESTINATION "${_mages_notices}" RENAME "${_dep}.txt" COMPONENT FlutterAndroid)
    endforeach()
    foreach(_port IN ITEMS avcpp boost-circular-buffer brotli bzip2 concurrentqueue dav1d ffmpeg fmt fribidi
                          freetype glm harfbuzz libarchive libass libiconv liblzma libogg libpng libvorbis
                          libwebp lz4 openal-soft openssl pugixml readerwriterqueue sdl3 toml11 unordered-dense
                          utfcpp zlib zstd)
        install(FILES "${VCPKG_INSTALLED_DIR}/${VCPKG_TARGET_TRIPLET}/share/${_port}/copyright"
            DESTINATION "${_mages_notices}/vcpkg" RENAME "${_port}.txt" COMPONENT FlutterAndroid)
    endforeach()
endif()
if(TARGET aether_cmvs_android_runtime)
    add_dependencies(aether_flutter_android aether_cmvs_android_runtime)
    target_compile_definitions(aether_flutter_android PRIVATE AETHER_FLUTTER_ANDROID_CMVS)
    install(TARGETS aether_cmvs_android_runtime LIBRARY DESTINATION "${ANDROID_ABI}" COMPONENT FlutterAndroid)
    set(_cmvs_notices assets/licenses/cmvs)
    install(FILES "${AETHERKIRI_CMVS_DIR}/LICENSE-APACHE" "${AETHERKIRI_CMVS_DIR}/LICENSE-MIT"
        DESTINATION "${_cmvs_notices}" COMPONENT FlutterAndroid)
    get_target_property(_cmvs_rust_notices aether_cmvs_android_runtime AETHER_CMVS_RUST_NOTICES)
    install(DIRECTORY "${_cmvs_rust_notices}/" DESTINATION "${_cmvs_notices}/rust" COMPONENT FlutterAndroid)
endif()
if(_standalone_softpal)
    set(_softpal_notices assets/licenses/softpal)
    install(FILES "${AETHERKIRI_SOFTPAL_DIR}/aether_runtime/COPYING"
        DESTINATION "${_softpal_notices}" RENAME AetherSoftPal.txt COMPONENT FlutterAndroid)
    foreach(_stb IN ITEMS stb_image stb_image_write)
        file(READ "${AETHERKIRI_SOFTPAL_DIR}/third_party/${_stb}.h" _stb_header)
        string(FIND "${_stb_header}" "This software is available under 2 licenses" _stb_license_start)
        if(_stb_license_start LESS 0)
            message(FATAL_ERROR "Could not find the pinned SoftPal ${_stb} license")
        endif()
        string(SUBSTRING "${_stb_header}" "${_stb_license_start}" -1 _stb_license)
        string(STRIP "${_stb_license}" _stb_license)
        string(REGEX REPLACE "[*]/$" "" _stb_license "${_stb_license}")
        file(WRITE "${CMAKE_CURRENT_BINARY_DIR}/softpal-${_stb}.txt" "${_stb_license}")
        install(FILES "${CMAKE_CURRENT_BINARY_DIR}/softpal-${_stb}.txt"
            DESTINATION "${_softpal_notices}" RENAME "${_stb}.txt" COMPONENT FlutterAndroid)
    endforeach()
    foreach(_port IN ITEMS boost-locale brotli bzip2 ffmpeg fmt freetype libiconv libogg libpng
                           libvorbis lua nlohmann-json openal-soft openssl sdl2 sdl2-mixer spdlog zlib zstd)
        install(FILES "${VCPKG_INSTALLED_DIR}/${VCPKG_TARGET_TRIPLET}/share/${_port}/copyright"
            DESTINATION "${_softpal_notices}/vcpkg" RENAME "${_port}.txt" COMPONENT FlutterAndroid)
    endforeach()
endif()
if(TARGET aether_siglus_runtime)
    set(_siglus_notices assets/licenses/siglus)
    install(FILES "${AETHERKIRI_SIGLUS_DIR}/LICENSE-MPL-2.0"
        DESTINATION "${_siglus_notices}" RENAME AetherSiglus.txt COMPONENT FlutterAndroid)
    install(FILES "${AETHERKIRI_KRKR_DIR}/LICENSE"
        DESTINATION "${_siglus_notices}" RENAME AetherKrkr.txt COMPONENT FlutterAndroid)
    get_target_property(_siglus_rust_notices siglus_scene_vm_rs AETHER_SIGLUS_RUST_NOTICES)
    install(DIRECTORY "${_siglus_rust_notices}/"
        DESTINATION "${_siglus_notices}/rust" COMPONENT FlutterAndroid)
    foreach(_port IN ITEMS libjpeg-turbo openal-soft)
        install(FILES "${VCPKG_INSTALLED_DIR}/${VCPKG_TARGET_TRIPLET}/share/${_port}/copyright"
            DESTINATION "${_siglus_notices}/vcpkg" RENAME "${_port}.txt" COMPONENT FlutterAndroid)
    endforeach()
endif()
if(TARGET aether_exhibit_provider)
    set(_exhibit_notices assets/licenses/exhibit)
    file(READ "${AETHERKIRI_EXHIBIT_DIR}/third_party/stb/stb_image.h" _stb_header)
    string(FIND "${_stb_header}" "This software is available under 2 licenses" _stb_license_start)
    if(_stb_license_start LESS 0)
        message(FATAL_ERROR "Could not find the pinned ExHIBIT stb_image license")
    endif()
    string(SUBSTRING "${_stb_header}" "${_stb_license_start}" -1 _stb_license)
    string(STRIP "${_stb_license}" _stb_license)
    string(REGEX REPLACE "[*]/$" "" _stb_license "${_stb_license}")
    file(WRITE "${CMAKE_CURRENT_BINARY_DIR}/stb_image.txt" "${_stb_license}")
    install(FILES "${CMAKE_CURRENT_BINARY_DIR}/stb_image.txt"
        DESTINATION "${_exhibit_notices}" COMPONENT FlutterAndroid)
    foreach(_port IN ITEMS boost-locale brotli bzip2 ffmpeg fmt freetype libiconv libogg libpng
                           libvorbis lua nlohmann-json openal-soft openssl sdl2 spdlog zlib zstd)
        install(FILES "${VCPKG_INSTALLED_DIR}/${VCPKG_TARGET_TRIPLET}/share/${_port}/copyright"
            DESTINATION "${_exhibit_notices}/vcpkg" RENAME "${_port}.txt" COMPONENT FlutterAndroid)
    endforeach()
endif()
if(TARGET aether_majiro_runtime)
    if(NOT BUILD_NATIVE_HOST_MOVIES OR NOT BUILD_NATIVE_HOST_ARCHIVE_IMPORT)
        message(FATAL_ERROR "Flutter Android Majiro requires native movie and save support")
    endif()
    # A build dependency keeps the provider in the package without a DT_NEEDED
    # edge from the API 24 runtime host.
    add_dependencies(aether_flutter_android aether_majiro_runtime)
    target_compile_definitions(aether_flutter_android PRIVATE AETHER_FLUTTER_ANDROID_MAJIRO)
    install(TARGETS aether_majiro_runtime LIBRARY DESTINATION "${ANDROID_ABI}" COMPONENT FlutterAndroid)
    set(_majiro_notices assets/licenses/majiro)
    install(FILES "${AETHERKIRI_MAJIRO_DIR}/LICENSE"
        DESTINATION "${_majiro_notices}" RENAME ReMajiro.txt COMPONENT FlutterAndroid)
    install(FILES "${CMAKE_SOURCE_DIR}/packages/AetherUnzip/LICENSE"
        DESTINATION "${_majiro_notices}" RENAME AetherUnzip.txt COMPONENT FlutterAndroid)
    get_target_property(_majiro_rust_notices aether_majiro_runtime AETHER_MAJIRO_RUST_NOTICES)
    install(DIRECTORY "${_majiro_rust_notices}/"
        DESTINATION "${_majiro_notices}/rust" COMPONENT FlutterAndroid)
    foreach(_port IN ITEMS brotli bzip2 ffmpeg freetype libarchive libiconv liblzma libpng lz4 openal-soft openssl zlib zstd)
        install(FILES "${VCPKG_INSTALLED_DIR}/${VCPKG_TARGET_TRIPLET}/share/${_port}/copyright"
            DESTINATION "${_majiro_notices}/vcpkg" RENAME "${_port}.txt" COMPONENT FlutterAndroid)
    endforeach()
endif()
if(TARGET aether_entisgls_runtime)
    install(TARGETS aether_entisgls_runtime LIBRARY DESTINATION "${ANDROID_ABI}" COMPONENT FlutterAndroid)
    set(_entisgls_notices assets/licenses/entisgls)
    foreach(_notice IN ITEMS
        EntisGLS/license.txt
        vendor/sdl3/LICENSE.txt
        vendor/sdl3-provenance.json
        vendor/official-loquaty/LICENSE
        vendor/official-tinygltf/LICENSE
        vendor/kirikiroid2/LICENSE
        vendor/kirikiroid2/tjs2/LICENSE
        vendor/kirikiroid2/ncbind/LICENSE)
        get_filename_component(_notice_directory "${_notice}" DIRECTORY)
        install(FILES "${AETHERKIRI_ENTISGLS_DIR}/${_notice}"
            DESTINATION "${_entisgls_notices}/${_notice_directory}" COMPONENT FlutterAndroid)
    endforeach()
    # The embedded provider links vcpkg FreeType and its codec dependencies.
    foreach(_port IN ITEMS boost-locale brotli bzip2 freetype libpng lua nlohmann-json oniguruma openssl zlib zstd)
        install(FILES "${VCPKG_INSTALLED_DIR}/${VCPKG_TARGET_TRIPLET}/share/${_port}/copyright"
            DESTINATION "${_entisgls_notices}/vcpkg" RENAME "${_port}.txt" COMPONENT FlutterAndroid)
    endforeach()
endif()
if(TARGET aether_flash_session)
    target_sources(aether_flutter_android PRIVATE flash_jni.cpp)
    target_compile_definitions(aether_flutter_android PRIVATE AETHER_FLUTTER_ANDROID_FLASH)
    target_link_libraries(aether_flutter_android PRIVATE aether_flash_session)
    install(TARGETS aether_flash_session LIBRARY DESTINATION "${ANDROID_ABI}" COMPONENT FlutterAndroid)
endif()
if(TARGET aether_n2system_runtime)
    get_target_property(_n2system_images aether_n2system_runtime AETHERKIRI_N2SYSTEM_SHARED_TARGETS)
    foreach(_image IN LISTS _n2system_images)
        install(FILES "$<TARGET_FILE:${_image}>" DESTINATION "${ANDROID_ABI}" COMPONENT FlutterAndroid)
    endforeach()
    if(NOT BUILD_GODOT_EXTENSION)
        get_target_property(_n2system_publish aether_n2system_runtime AETHERKIRI_N2SYSTEM_PUBLISH_DIR)
        install(FILES "${_n2system_publish}/aether-n2system-veldrid-license.txt"
            DESTINATION assets COMPONENT FlutterAndroid)
        set(_n2_notices assets/licenses/n2system)
        install(FILES "${AETHERKIRI_N2SYSTEM_DIR}/LICENSE.TXT"
            DESTINATION "${_n2_notices}" RENAME AetherN2System.txt COMPONENT FlutterAndroid)
        foreach(_notice IN ITEMS LICENSE LICENSE.en LICENSE_E.mplus LICENSE_J.mplus)
            install(FILES "${AETHERKIRI_N2SYSTEM_DIR}/fonts/${_notice}"
                DESTINATION "${_n2_notices}/fonts" COMPONENT FlutterAndroid)
        endforeach()
        install(FILES "${AETHERKIRI_N2SYSTEM_DIR}/third_party/FFmpeg.AutoGen/LICENSE.txt"
            DESTINATION "${_n2_notices}" RENAME FFmpeg.AutoGen.txt COMPONENT FlutterAndroid)
        install(FILES "${AETHERKIRI_N2SYSTEM_DIR}/third_party/OpenAL-CS/LICENSE"
            DESTINATION "${_n2_notices}" RENAME OpenAL-CS.txt COMPONENT FlutterAndroid)
        foreach(_port IN ITEMS brotli bzip2 ffmpeg fmt freetype libiconv libpng openal-soft zlib)
            install(FILES "${VCPKG_INSTALLED_DIR}/${VCPKG_TARGET_TRIPLET}/share/${_port}/copyright"
                DESTINATION "${_n2_notices}/native" RENAME "${_port}.txt" COMPONENT FlutterAndroid)
        endforeach()
    endif()
endif()
if(TARGET aether_onscripter_runtime OR TARGET aether_system3_runtime OR
   TARGET aether_xsystem35_runtime OR TARGET aether_xsystem4_runtime OR
   TARGET aether_systemnnn_runtime OR TARGET aether_krkr2_runtime OR TARGET aether_exhibit_provider OR
   _standalone_softpal OR BUILD_NATIVE_HOST_PROVIDER_MEDIA)
    find_package(SDL2 CONFIG REQUIRED)
    if(TARGET SDL2::SDL2)
        install(FILES "$<TARGET_FILE:SDL2::SDL2>"
            DESTINATION "${ANDROID_ABI}" COMPONENT FlutterAndroid)
    endif()
endif()

if(TARGET aether_krkr2_runtime)
    find_package(OpenMP REQUIRED COMPONENTS CXX)
    foreach(_library IN LISTS OpenMP_CXX_LIBRARIES)
        if(_library MATCHES "/libomp\\.so$")
            install(FILES "${_library}" DESTINATION "${ANDROID_ABI}" COMPONENT FlutterAndroid)
        endif()
    endforeach()
endif()

if(NOT ANDROID_STL STREQUAL "c++_shared")
    message(FATAL_ERROR "The Flutter Android host requires ANDROID_STL=c++_shared")
endif()
if(ANDROID_ABI STREQUAL "arm64-v8a")
    set(_android_arch aarch64-linux-android)
elseif(ANDROID_ABI STREQUAL "x86_64")
    set(_android_arch x86_64-linux-android)
else()
    message(FATAL_ERROR "Unsupported Flutter Android ABI: ${ANDROID_ABI}")
endif()
file(GLOB _android_stl "$ENV{ANDROID_NDK_HOME}/toolchains/llvm/prebuilt/*/sysroot/usr/lib/${_android_arch}/libc++_shared.so")
if(NOT _android_stl)
    message(FATAL_ERROR "Could not find libc++_shared.so for ${ANDROID_ABI} in the selected NDK")
endif()
install(FILES ${_android_stl} DESTINATION "${ANDROID_ABI}" COMPONENT FlutterAndroid)
