vcpkg_from_github(
    OUT_SOURCE_PATH source
    REPO wamsoft/psdparse
    REF f521d2fcf23ca77260d8bbdf97dcd24447e5a97e
    SHA512 c8dd68ac5021c5ad18df2fd9a139353290cf56d733ff2df427477e07e7f8f8d90d42341ae668d60362dd4befda11b4066ec0ae041207ae53fe37c1dc321388bf
)
# KiriKiri applies its compatibility fixes to a build-tree copy of two sources.
file(COPY "${source}/CMakeLists.txt" "${source}/psdparse" DESTINATION "${CURRENT_PACKAGES_DIR}/share/${PORT}")
vcpkg_install_copyright(FILE_LIST "${source}/LICENSE")
set(VCPKG_POLICY_EMPTY_INCLUDE_FOLDER enabled)
