vcpkg_check_linkage(ONLY_STATIC_LIBRARY)
vcpkg_from_github(
    OUT_SOURCE_PATH source
    REPO aaronsgiles/ymfm
    REF 16e1d4281a59a60e589cf21f6b93329a8be5ff7a
    SHA512 4e83b309a6694d586e694242b3f1754a6af989061562b5d130c40c4faa063ee0f7efeefd92119637d343086ac5974c2eefcfcb410e38601eb343ca4ad0d9aa7e
)
file(COPY "${CMAKE_CURRENT_LIST_DIR}/CMakeLists.txt" DESTINATION "${source}")
vcpkg_cmake_configure(SOURCE_PATH "${source}")
vcpkg_cmake_install()
vcpkg_cmake_config_fixup(CONFIG_PATH lib/cmake/ymfm)
file(REMOVE_RECURSE "${CURRENT_PACKAGES_DIR}/debug/include")
vcpkg_install_copyright(FILE_LIST "${source}/LICENSE")
