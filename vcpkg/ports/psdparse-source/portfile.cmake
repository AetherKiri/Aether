set(revision a85a9eee5b6bc7fc4ea6d3b05e77d35484b3c7a1)
vcpkg_from_github(
    OUT_SOURCE_PATH source
    REPO wamsoft/psdparse
    REF "${revision}"
    SHA512 ebce300b90b3a00b448bdb6d2f6eb6c5d025115c166bcd428d7006900ecd9b21673d2dc36b5680ca0673fac761c37a2af1f698045d1efaf0e789e1e0d9876fa1
    PATCHES reset-document.patch
)
file(COPY "${source}/CMakeLists.txt" "${source}/psdparse" DESTINATION "${CURRENT_PACKAGES_DIR}/share/${PORT}/${revision}")
vcpkg_install_copyright(FILE_LIST "${source}/LICENSE")
set(VCPKG_POLICY_EMPTY_INCLUDE_FOLDER enabled)
# Changing the source path invalidates stale objects even with archive timestamps.
file(WRITE "${CURRENT_PACKAGES_DIR}/share/${PORT}/${PORT}-config.cmake"
    "set(PSDPARSE_SOURCE_DIR \"\${CMAKE_CURRENT_LIST_DIR}/${revision}\")\n")
