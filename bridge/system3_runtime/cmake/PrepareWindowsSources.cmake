function(aether_system3_prepare_windows_sources core sources)
    set(generated "${CMAKE_CURRENT_BINARY_DIR}/generated")
    file(MAKE_DIRECTORY "${generated}")

    # The embedded core resolves absolute UTF-8 paths. Use wide CRT file
    # operations so games work independently of the process ANSI code page.
    foreach(relative IN ITEMS config.cpp fileio.cpp generic/mako.cpp sys/ags.cpp sys/music_decoder.cpp)
        set(source "${core}/src/${relative}")
        set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${source}")
        file(READ "${source}" code)
        get_filename_component(name "${relative}" NAME)
        if(relative STREQUAL "sys/music_decoder.cpp")
            string(REPLACE "drmp3_init_file(&mp3, path.c_str(), nullptr)"
                "drmp3_init_file_w(&mp3, std::filesystem::u8path(path).c_str(), nullptr)"
                code "${code}")
            string(REPLACE "vorbis = stb_vorbis_open_filename(path.c_str(), &error, nullptr);"
                [=[if (auto* file = system3_windows_fopen(path.c_str(), "rb"))
			vorbis = stb_vorbis_open_file(file, true, &error, nullptr);
		else
			error = VORBIS_file_open_failure;]=]
                code "${code}")
            set(system3_music_decoder "${generated}/${name}" PARENT_SCOPE)
        else()
            string(REPLACE "fopen(" "system3_windows_fopen(" code "${code}")
            if(relative STREQUAL "fileio.cpp")
                string(REPLACE "return stat(" "return system3_windows_stat(" code "${code}")
            endif()
        endif()
        file(GENERATE OUTPUT "${generated}/${name}"
            CONTENT "#include \"system3_windows_file.h\"\n${code}")
        list(REMOVE_ITEM ${sources} "${source}")
        list(APPEND ${sources} "${generated}/${name}")
    endforeach()
    set(${sources} "${${sources}}" PARENT_SCOPE)
endfunction()

function(aether_system3_prepare_windows_notices core)
    set(notices "${CMAKE_BINARY_DIR}/flutter-windows-provider-licenses/system3")
    file(MAKE_DIRECTORY "${notices}")
    configure_file("${core}/COPYING.txt" "${notices}/AetherSystem3-COPYING.txt" COPYONLY)
    configure_file("${core}/deps/ymfm/LICENSE" "${notices}/ymfm-LICENSE.txt" COPYONLY)

    # The bundled single-header decoders carry their notices in the source files.
    foreach(decoder IN ITEMS dr_libs/dr_mp3 stb/stb_vorbis)
        set(header "${core}/deps/${decoder}.h")
        set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${header}")
        file(READ "${header}" code)
        string(FIND "${code}" "This software is available" start REVERSE)
        if(start EQUAL -1)
            message(FATAL_ERROR "License notice is missing from ${header}")
        endif()
        string(SUBSTRING "${code}" ${start} -1 notice)
        get_filename_component(name "${decoder}" NAME)
        file(GENERATE OUTPUT "${notices}/${name}-LICENSE.txt" CONTENT "${notice}")
    endforeach()
endfunction()
