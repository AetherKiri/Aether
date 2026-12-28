set(revision 66de5fa890598201269be2fa3c1212b38826f3af)
vcpkg_from_github(
    OUT_SOURCE_PATH source
    REPO wamsoft/psdfile
    REF "${revision}"
    SHA512 429656bc131fed6366a46fa2b13314fe5cadb1176a3e41fe81662f2508698f9f122c2b6ffe0f272bd1a5e69f1fffcb668b99a33ffc7e55ba45030c15aea782c2
)
# Aether's Layer buffers use RGBA. Leave the psd:// BMP writer in BGRA.
vcpkg_replace_string("${source}/psdclass.cpp"
    "getLayerImage(lay, buffer, psd::BGRA_LE,"
    "getLayerImage(lay, buffer, psd::ColorFormat(0, 8, 16, 24),")
vcpkg_replace_string("${source}/psdclass.cpp"
    "getMergedImage(buffer, psd::BGRA_LE,"
    "getMergedImage(buffer, psd::ColorFormat(0, 8, 16, 24),")
vcpkg_replace_string("${source}/psdclass.cpp"
    "memcpy(buf + (size_t)y * width * 4,\n\t\t       src + (tjs_intptr_t)y * pitch, (size_t)width * 4);"
    "copyPsdPixelRow(buf + (size_t)y * width * 4, src + (tjs_intptr_t)y * pitch, width);")
vcpkg_replace_string("${source}/psdclass_render.cpp"
    "memcpy(buf + (size_t)y * pitch, &bgra[(size_t)y * w * 4], (size_t)w * 4);"
    "copyPsdPixelRow(buf + (tjs_intptr_t)y * pitch, &bgra[(size_t)y * w * 4], w);")

# The host supplies its own TJS stream adapter and links the plugin statically.
foreach(file main.cpp psdclass.h psdclass_conv.h psdclass.cpp psdclass_meta.cpp
             psdclass_render.cpp LicensesGen.cpp manual.tjs)
    file(INSTALL "${source}/${file}" DESTINATION "${CURRENT_PACKAGES_DIR}/share/${PORT}/${revision}")
endforeach()
# Upstream records the plugin license and authors in its README.
vcpkg_install_copyright(FILE_LIST "${source}/README.md")
set(VCPKG_POLICY_EMPTY_INCLUDE_FOLDER enabled)
# Changing the source path invalidates stale objects even with archive timestamps.
file(WRITE "${CURRENT_PACKAGES_DIR}/share/${PORT}/${PORT}-config.cmake"
    "set(PSDFILE_SOURCE_DIR \"\${CMAKE_CURRENT_LIST_DIR}/${revision}\")\n")
