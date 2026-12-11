# The pinned provider searches SDL's base directory for default.otf. Embedded
# Android SDL has no Activity or useful base directory. Accept the same
# default_font option Flutter already passes to other native providers.
set(entis_provider_directory "${AETHERKIRI_ENTISGLS_DIR}/aether_runtime/src")
set(entis_provider "${entis_provider_directory}/provider.cpp")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${entis_provider}")
file(READ "${entis_provider}" entis_provider_source)
string(REPLACE "\r\n" "\n" entis_provider_source "${entis_provider_source}")
string(SHA256 entis_provider_hash "${entis_provider_source}")
if(NOT entis_provider_hash STREQUAL "057f7db57c32c7129ecbdd5577319e1fdb5b78198f43fa5abe1da64834326227")
    message(FATAL_ERROR "EntisGLS provider source changed. Recheck the Flutter Android default_font adaptation.")
endif()

string(REPLACE "    std::thread worker;"
    "    std::string defaultFont;\n    std::thread worker;"
    entis_provider_source "${entis_provider_source}")
string(REPLACE "if (const auto* base = SDL_GetBasePath(); base) {"
    "if (const auto* base = config.fallbackFont.empty() ? SDL_GetBasePath() : nullptr; base) {"
    entis_provider_source "${entis_provider_source}")
string(REPLACE "        for (const auto& font : DiscoverBundledFonts(p.root))"
    "        p.config.fallbackFont = p.defaultFont;\n        for (const auto& font : DiscoverBundledFonts(p.root))"
    entis_provider_source "${entis_provider_source}")
# SDL can fail before SakuraGL initializes its global sprite lock.
string(REPLACE [=[        size_t remainingSprites = 0;
        VisitLegacySprites([](const SakuraGL::SGLSprite&, void* user) { ++*static_cast<size_t*>(user); }, &remainingSprites);
        log(remainingSprites ? ENGINE_RUNTIME_LOG_WARNING : ENGINE_RUNTIME_LOG_DEBUG,
            "Sprites remaining after VM shutdown: " + std::to_string(remainingSprites));
        if (sdk) { SakuraGL::Finalize(); sdk = false; }]=]
    [=[        if (sdk) {
            size_t remainingSprites = 0;
            VisitLegacySprites([](const SakuraGL::SGLSprite&, void* user) { ++*static_cast<size_t*>(user); }, &remainingSprites);
            log(remainingSprites ? ENGINE_RUNTIME_LOG_WARNING : ENGINE_RUNTIME_LOG_DEBUG,
                "Sprites remaining after VM shutdown: " + std::to_string(remainingSprites));
            SakuraGL::Finalize();
            sdk = false;
        }]=]
    entis_provider_source "${entis_provider_source}")
string(REPLACE "    if (key != \"entisgls_config\" && key != \"master_volume\") return ENGINE_RESULT_NOT_SUPPORTED;"
    [=[    if (key == "default_font") {
        return guard(opaque, [&](Player& p) {
            if (p.opened) throw std::runtime_error("Set the EntisGLS default font before opening the game");
            p.defaultFont = value->value_utf8;
        });
    }
    if (key != "entisgls_config" && key != "master_volume") return ENGINE_RESULT_NOT_SUPPORTED;]=]
    entis_provider_source "${entis_provider_source}")

set(entis_android_provider "${CMAKE_CURRENT_BINARY_DIR}/flutter-android/provider.cpp")
file(CONFIGURE OUTPUT "${entis_android_provider}" CONTENT "${entis_provider_source}" @ONLY)
get_target_property(entis_provider_sources aether_entisgls_runtime SOURCES)
list(REMOVE_ITEM entis_provider_sources src/provider.cpp)
set_property(TARGET aether_entisgls_runtime PROPERTY SOURCES
    "${entis_provider_sources};${entis_android_provider}")
target_include_directories(aether_entisgls_runtime PRIVATE "${entis_provider_directory}")
