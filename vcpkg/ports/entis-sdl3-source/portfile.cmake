# The embedded runtime compiles SDL with its own drivers and symbol visibility.
# Keep this separate from the application's SDL3 libraries and headers.
vcpkg_download_distfile(archive
    URLS "https://github.com/libsdl-org/SDL/releases/download/release-${VERSION}/SDL3-${VERSION}.tar.gz"
    FILENAME "SDL3-${VERSION}.tar.gz"
    SHA512 74a5ee1e5bba138a8daa710e200ac3585c60f696311c46252d86bc685c55e8271cd0d68439f8e13ca515b702d46ef58914d0f7b2352019870a5763ed79739e9a
)
vcpkg_extract_source_archive(source ARCHIVE "${archive}")
set(destination "${CURRENT_PACKAGES_DIR}/share/${PORT}")
foreach(path CMakeLists.txt LICENSE.txt README.md REVISION.txt cmake include src build-scripts wayland-protocols)
    file(COPY "${source}/${path}" DESTINATION "${destination}")
endforeach()
vcpkg_install_copyright(FILE_LIST "${source}/LICENSE.txt")
set(VCPKG_POLICY_EMPTY_INCLUDE_FOLDER enabled)
