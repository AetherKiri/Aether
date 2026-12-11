find_package(nlohmann_json CONFIG REQUIRED)

add_executable(aether-flutter-web playback.cpp)
set_target_properties(aether-flutter-web PROPERTIES OUTPUT_NAME aether_runtime SUFFIX ".js")
target_link_libraries(aether-flutter-web PRIVATE aether_native_host nlohmann_json::nlohmann_json)
if(TARGET aether_krkr2_runtime)
    # Retain static plugin registration objects as in the Godot Web module.
    target_link_libraries(aether-flutter-web PRIVATE "$<LINK_LIBRARY:WHOLE_ARCHIVE,$<TARGET_FILE:krkr2plugin>>")
    target_sources(aether-flutter-web PRIVATE kirikiri_platform.cpp)
endif()
target_link_options(aether-flutter-web PRIVATE
    --no-entry
    -lidbfs.js
    -lnodefs.js
    -sMODULARIZE=1
    -sEXPORT_NAME=createAetherRuntime
    -sENVIRONMENT=web,worker,node
    -sFORCE_FILESYSTEM=1
    -sEXPORTED_RUNTIME_METHODS=ccall,FS,IDBFS,NODEFS,UTF8ToString,HEAPU8,ENV
    -sPTHREAD_POOL_SIZE=4
    -sINITIAL_MEMORY=134217728
    -sALLOW_MEMORY_GROWTH=1)
