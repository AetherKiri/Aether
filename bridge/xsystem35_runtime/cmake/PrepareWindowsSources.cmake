function(aether_xsystem35_prepare_windows_sources core generated source_list)
    # Keep the pinned standalone sources intact. The Windows Flutter DLL
    # owns the SDL surfaces and uses the same in-game modals as Linux.
    foreach(name IN ITEMS cmdv.c event.c filecheck.c font.c input_modal.c menu.c midi.tsf.c mmap.c)
        set(source "${core}/src/${name}")
        set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${source}")
        file(READ "${source}" code)
        if(name STREQUAL "cmdv.c")
            string(REPLACE "#include <sys/time.h>" "" code "${code}")
        elseif(name MATCHES "^(event|font)\\.c$")
            string(REPLACE "#ifdef _WIN32" "#if defined(_WIN32) && !defined(XSYSTEM35_EMBEDDED)"
                code "${code}")
        elseif(name MATCHES "^(input_modal|menu)\\.c$")
            string(REPLACE "#ifndef _WIN32" "#if !defined(_WIN32) || defined(XSYSTEM35_EMBEDDED)"
                code "${code}")
            if(name STREQUAL "menu.c")
                string(REPLACE "sdl_ShowMessageBox(" "embedded_message_box(" code "${code}")
                string(REPLACE "static bool confirm_lose_progress" [=[static bool embedded_message_box(const SDL_MessageBoxData *data, int *button) {
	bool shown = xsystem35_windows_message_box(data, button);
	xsystem35_host_checkpoint();
	return shown;
}

static bool confirm_lose_progress]=] code "${code}")
            else()
                # MI retains the old string when cancelled. MJ uses the
                # in-game editor and returns NULL, with no dialog title.
                string(REPLACE [=[	str_buf_init(p->oldstring, p->max);
	modal_run(&st.base);

	p->newstring = st.accepted ? str_buf : p->oldstring;]=] [=[	str_buf_init(p->oldstring, p->max);
	const char *title = p->title && *p->title ? p->title : _("Enter a string");
	int result = xsystem35_windows_prompt_text(title, p->oldstring, p->max, str_buf, str_bufsz);
	xsystem35_host_checkpoint();
	if (result >= 0) {
		p->newstring = result ? str_buf : p->oldstring;
		return true;
	}
	modal_run(&st.base);

	p->newstring = st.accepted ? str_buf : p->oldstring;]=] code "${code}")
                string(REPLACE [=[bool input_modal_number(INPUTNUM_PARAM *p) {
	struct number_state st]=] [=[bool input_modal_number(INPUTNUM_PARAM *p) {
	const char *title = p->title && *p->title ? p->title : _("Enter a number");
	int result = xsystem35_windows_prompt_number(title, p->def, p->min, p->max, &p->value);
	xsystem35_host_checkpoint();
	if (result >= 0)
		return result != 0;
	struct number_state st]=] code "${code}")
            endif()
        elseif(name STREQUAL "filecheck.c")
            string(REPLACE [=[int mkdir_p(const char *path_utf8)
{]=] [=[int mkdir_p(const char *path_utf8)
{
#ifdef XSYSTEM35_EMBEDDED
	return xsystem35_windows_mkdir_p(path_utf8);
#else]=] code "${code}")
            string(REPLACE [=[	return 0;
}

/* list up file in current directory */]=] [=[	return 0;
#endif
}

/* list up file in current directory */]=] code "${code}")
            string(REPLACE "MB_ERR_INVALID_CHARS, path_utf8, -1"
                "MB_ERR_INVALID_CHARS, xsystem35_host_path(path_utf8, type != 'r'), -1"
                code "${code}")
            string(REPLACE "MB_ERR_INVALID_CHARS, canonical_path, -1"
                "MB_ERR_INVALID_CHARS, xsystem35_host_path(canonical_path, 1), -1"
                code "${code}")
            string(REPLACE [=[MB_ERR_INVALID_CHARS, path, -1, wpath, PATH_MAX + 1) &&
	    _waccess]=] [=[MB_ERR_INVALID_CHARS, xsystem35_host_path(path, 0), -1, wpath, PATH_MAX + 1) &&
	    _waccess]=] code "${code}")
        elseif(name STREQUAL "midi.tsf.c")
            string(REPLACE [=[		extern const unsigned char xsystem35_soundfont_start[], xsystem35_soundfont_end[];
		synth = tsf_load_memory(xsystem35_soundfont_start,
				(int)((uintptr_t)xsystem35_soundfont_end - (uintptr_t)xsystem35_soundfont_start));]=]
                [=[		int size = 0;
		const unsigned char *bytes = xsystem35_windows_soundfont(&size);
		if (bytes)
			synth = tsf_load_memory(bytes, size);]=] code "${code}")
        elseif(name STREQUAL "mmap.c")
            string(REPLACE [=[CreateFile(path, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING,
							  FILE_ATTRIBUTE_NORMAL | FILE_FLAG_RANDOM_ACCESS, NULL)]=]
                "xsystem35_windows_map_open(path, GENERIC_READ, OPEN_EXISTING)" code "${code}")
            string(REPLACE [=[CreateFile(path, GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ, NULL, OPEN_ALWAYS,
							  FILE_ATTRIBUTE_NORMAL | FILE_FLAG_RANDOM_ACCESS, NULL)]=]
                "xsystem35_windows_map_open(path, GENERIC_READ | GENERIC_WRITE, OPEN_ALWAYS)" code "${code}")
            string(REPLACE "if (!hFile)" "if (hFile == INVALID_HANDLE_VALUE)" code "${code}")
        endif()
        file(GENERATE OUTPUT "${generated}/${name}" CONTENT "${code}")
        list(REMOVE_ITEM ${source_list} "${source}")
        list(APPEND ${source_list} "${generated}/${name}")
    endforeach()
    set(${source_list} "${${source_list}}" PARENT_SCOPE)
endfunction()

function(aether_xsystem35_prepare_windows_notices core)
    set(notices "${CMAKE_BINARY_DIR}/flutter-windows-provider-licenses/xsystem35")
    file(MAKE_DIRECTORY "${notices}")
    configure_file("${core}/COPYING" "${notices}/AetherSystem35-COPYING.txt" COPYONLY)
    configure_file("${core}/soundfonts/README.md" "${notices}/TimGM6mb-NOTICE.md" COPYONLY)
    configure_file("${core}/soundfonts/COPYING" "${notices}/TimGM6mb-COPYING.txt" COPYONLY)
    configure_file("${core}/vendor/tinysoundfont/LICENSE" "${notices}/TinySoundFont-LICENSE.txt" COPYONLY)
    configure_file("${core}/licenses/microui.txt" "${notices}/microui.txt" COPYONLY)
    configure_file("${uchardet_DIR}/copyright" "${notices}/uchardet.txt" COPYONLY)

    # The bundled cJSON implementation carries its notice in the source.
    set(cjson "${core}/src/cJSON.c")
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${cjson}")
    file(READ "${cjson}" code)
    string(FIND "${code}" "*/" last)
    if(last EQUAL -1)
        message(FATAL_ERROR "cJSON notice is missing from ${cjson}")
    endif()
    math(EXPR length "${last} + 2")
    string(SUBSTRING "${code}" 0 ${length} notice)
    file(GENERATE OUTPUT "${notices}/cJSON-LICENSE.txt" CONTENT "${notice}\n")
endfunction()
