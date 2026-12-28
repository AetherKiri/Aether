vcpkg_from_github(
    OUT_SOURCE_PATH source
    REPO leshade/loquaty
    REF 37fe2440bf2c1661e197535ed8c0a7609ffa528f
    SHA512 fba66a97a503a0ea834253bf7ca9a3c13f12bc51a3ca10dba3c2fe30d65880430c439617e4e09c90596077d8fcee68b197507e2664e6a306728a96e3a72f8263
)
# EntisGLS generates platform-specific copies of selected translation units.
file(COPY "${source}/Loquaty/include" "${source}/Loquaty/source"
    DESTINATION "${CURRENT_PACKAGES_DIR}/share/${PORT}/Loquaty")
vcpkg_install_copyright(FILE_LIST "${source}/LICENSE")
set(VCPKG_POLICY_EMPTY_INCLUDE_FOLDER enabled)
