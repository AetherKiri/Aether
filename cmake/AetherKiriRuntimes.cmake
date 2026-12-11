# The normal product keeps every currently supported runtime enabled. A fresh
# selective build can turn the default off and opt into individual runtimes;
# explicit per-runtime cache settings always take precedence.
option(AETHERKIRI_RUNTIMES_DEFAULT "Enable supported runtimes by default" ON)
foreach(_aetherkiri_runtime IN ITEMS
        KRKR2 ARTEMIS_RUNTIME CATSYSTEM2 WA2 ONSCRIPTER SYSTEMNNN SYSTEM3 XSYSTEM35
        XSYSTEM4 MINORI ENTISGLS BGI SYSTEMC KAGUYA ESCUDE YURIS ADVHD
        FLASH TYRANO RENPY)
    option(AETHERKIRI_ENABLE_${_aetherkiri_runtime}
        "Enable the ${_aetherkiri_runtime} runtime" ${AETHERKIRI_RUNTIMES_DEFAULT})
endforeach()
set(_aetherkiri_exhibit_default ${AETHERKIRI_RUNTIMES_DEFAULT})
set(_aetherkiri_siglus_default ${AETHERKIRI_RUNTIMES_DEFAULT})
set(_aetherkiri_cmvs_default ${AETHERKIRI_RUNTIMES_DEFAULT})
set(_aetherkiri_mages_default ${AETHERKIRI_RUNTIMES_DEFAULT})
if(ANDROID AND BUILD_FLUTTER_ANDROID_HOST)
    set(_aetherkiri_exhibit_default OFF)
    set(_aetherkiri_siglus_default OFF)
    set(_aetherkiri_cmvs_default OFF)
    set(_aetherkiri_mages_default OFF)
endif()
option(AETHERKIRI_ENABLE_EXHIBIT "Enable the EXHIBIT runtime" ${_aetherkiri_exhibit_default})
option(AETHERKIRI_ENABLE_SIGLUS "Enable the SIGLUS runtime" ${_aetherkiri_siglus_default})
option(AETHERKIRI_ENABLE_CMVS "Enable the CMVS runtime" ${_aetherkiri_cmvs_default})
option(AETHERKIRI_ENABLE_MAGES "Enable the MAGES runtime" ${_aetherkiri_mages_default})
unset(_aetherkiri_exhibit_default)
unset(_aetherkiri_siglus_default)
unset(_aetherkiri_cmvs_default)
unset(_aetherkiri_mages_default)

# NativeAOT supplies desktop and mobile hosts. Web has no supported host.
set(_aetherkiri_n2system_default ${AETHERKIRI_RUNTIMES_DEFAULT})
if(WEB OR EMSCRIPTEN)
    set(_aetherkiri_n2system_default OFF)
endif()
option(AETHERKIRI_ENABLE_N2SYSTEM "Enable the N2System NativeAOT runtime" ${_aetherkiri_n2system_default})
unset(_aetherkiri_n2system_default)

# An authorized checkout enables NeXAS in full native builds. Public and
# selective builds remain independent of the private package.
set(AETHERKIRI_NEXAS_DIR "${CMAKE_SOURCE_DIR}/packages/AetherNeXAS"
    CACHE PATH "Path to an AetherNeXAS package checkout")
set(_nexas_default OFF)
if(NOT WEB AND NOT EMSCRIPTEN AND AETHERKIRI_RUNTIMES_DEFAULT AND
   AETHERKIRI_ENABLE_KRKR2 AND BUILD_ENGINE_API AND BUILD_GODOT_EXTENSION AND
   EXISTS "${AETHERKIRI_NEXAS_DIR}/cmake/AetherNeXASConfig.cmake")
    set(_nexas_default ON)
endif()
option(AETHERKIRI_ENABLE_NEXAS "Enable the NeXAS runtime" ${_nexas_default})
unset(_nexas_default)

# These providers were opt-in before runtime selection was introduced.
option(AETHERKIRI_ENABLE_RFVP "Enable the experimental RFVP runtime" OFF)
set(_majiro_default OFF)
if(APPLE AND NOT IOS AND NOT CMAKE_SYSTEM_NAME STREQUAL "iOS")
    set(_majiro_default ${AETHERKIRI_RUNTIMES_DEFAULT})
endif()
option(AETHERKIRI_ENABLE_MAJIRO "Enable the native Majiro runtime" ${_majiro_default})
unset(_majiro_default)
option(AETHERKIRI_ENABLE_SOFTPAL_RUNTIME "Enable the SoftPal runtime" OFF)
set(AETHERKIRI_NEXAS_DIR "${CMAKE_SOURCE_DIR}/packages/AetherNeXAS"
    CACHE PATH "Path to an AetherNeXAS package checkout")
set(_nexas_default OFF)
if(NOT WEB AND NOT EMSCRIPTEN AND AETHERKIRI_RUNTIMES_DEFAULT AND
   AETHERKIRI_ENABLE_KRKR2 AND BUILD_ENGINE_API AND BUILD_GODOT_EXTENSION AND
   EXISTS "${AETHERKIRI_NEXAS_DIR}/cmake/AetherNeXASConfig.cmake")
    set(_nexas_default ON)
endif()
option(AETHERKIRI_ENABLE_NEXAS "Enable the NeXAS runtime" ${_nexas_default})
unset(_nexas_default)

# QLIE is available on native product builds with the private package.
set(_aetherkiri_qlie_default OFF)
if(AETHERKIRI_RUNTIMES_DEFAULT AND BUILD_GODOT_EXTENSION AND NOT (WEB OR EMSCRIPTEN))
    if(EXISTS "${AETHERKIRI_ELIQ_DIR}/cmake/AetherELIQConfig.cmake")
        set(_aetherkiri_qlie_default ON)
    endif()
endif()
if(NOT "$ENV{AETHERKIRI_ENABLE_QLIE}" STREQUAL "")
    set(_aetherkiri_qlie_default "$ENV{AETHERKIRI_ENABLE_QLIE}")
endif()
option(AETHERKIRI_ENABLE_QLIE "Enable the AetherELIQ QLIE runtime" ${_aetherkiri_qlie_default})
unset(_aetherkiri_qlie_default)
if(AETHERKIRI_ENABLE_QLIE AND (WEB OR EMSCRIPTEN))
    message(FATAL_ERROR "QLIE requires a native target. Disable AETHERKIRI_ENABLE_QLIE for Web.")
endif()

# WA2 has an independent provider target and does not require KiriKiri.
foreach(_aetherkiri_runtime IN ITEMS ARTEMIS_RUNTIME CATSYSTEM2)
    if(AETHERKIRI_ENABLE_${_aetherkiri_runtime} AND NOT AETHERKIRI_ENABLE_KRKR2)
        message(FATAL_ERROR
            "${_aetherkiri_runtime} requires KRKR2; disable it or enable KRKR2")
    endif()
endforeach()

set(_aetherkiri_enabled_runtimes "")
foreach(_aetherkiri_runtime IN ITEMS
        KRKR2 ARTEMIS_RUNTIME CATSYSTEM2 WA2 ONSCRIPTER SYSTEMNNN SYSTEM3 XSYSTEM35
        XSYSTEM4 SIGLUS MAGES CMVS MINORI ENTISGLS BGI SYSTEMC KAGUYA ESCUDE YURIS ADVHD
        EXHIBIT FLASH TYRANO RENPY N2SYSTEM RFVP SOFTPAL_RUNTIME MAJIRO NEXAS QLIE)
    if(AETHERKIRI_ENABLE_${_aetherkiri_runtime})
        list(APPEND _aetherkiri_enabled_runtimes ${_aetherkiri_runtime})
    endif()
endforeach()
message(STATUS "Enabled runtimes: ${_aetherkiri_enabled_runtimes}")
unset(_aetherkiri_enabled_runtimes)
unset(_aetherkiri_runtime)
