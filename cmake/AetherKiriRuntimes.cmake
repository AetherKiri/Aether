# The normal product keeps every currently supported runtime enabled. A fresh
# selective build can turn the default off and opt into individual runtimes;
# explicit per-runtime cache settings always take precedence.
option(AETHERKIRI_RUNTIMES_DEFAULT "Enable supported runtimes by default" ON)
foreach(_aetherkiri_runtime IN ITEMS
        KRKR2 ARTEMIS_RUNTIME CATSYSTEM2 WA2 ONSCRIPTER SYSTEMNNN SHIINARIO SYSTEM3 XSYSTEM35
        XSYSTEM4 SIGLUS MAGES CMVS MINORI ENTISGLS BGI SYSTEMC KAGUYA ESCUDE YURIS ADVHD
        EXHIBIT FLASH TYRANO RENPY)
    option(AETHERKIRI_ENABLE_${_aetherkiri_runtime}
        "Enable the ${_aetherkiri_runtime} runtime" ${AETHERKIRI_RUNTIMES_DEFAULT})
endforeach()
# NativeAOT supplies desktop and mobile hosts. Web has no supported host.
set(_aetherkiri_n2system_default ${AETHERKIRI_RUNTIMES_DEFAULT})
if(WEB OR EMSCRIPTEN)
    set(_aetherkiri_n2system_default OFF)
endif()
option(AETHERKIRI_ENABLE_N2SYSTEM "Enable the N2System NativeAOT runtime" ${_aetherkiri_n2system_default})
unset(_aetherkiri_n2system_default)

set(AETHERKIRI_LIVEMAKER_DIR "${CMAKE_SOURCE_DIR}/packages/AetherLiveMaker"
    CACHE PATH "Path to the AetherLiveMaker integration checkout")
set(_livemaker_default OFF)
if(AETHERKIRI_RUNTIMES_DEFAULT AND NOT (WEB OR EMSCRIPTEN) AND
   EXISTS "${AETHERKIRI_LIVEMAKER_DIR}/aether_runtime/AetherLiveMaker.Host.csproj")
    set(_livemaker_default ON)
endif()
option(AETHERKIRI_ENABLE_LIVEMAKER "Enable LiveMaker 3 NativeAOT playback" ${_livemaker_default})
unset(_livemaker_default)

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
option(AETHERKIRI_ENABLE_LUCA "Enable the native Luca System runtime" OFF)
set(AETHERKIRI_LUCA_DIR "${CMAKE_SOURCE_DIR}/packages/AetherLuca" CACHE PATH "AetherLuca checkout")

# These providers were opt-in before runtime selection was introduced.
option(AETHERKIRI_ENABLE_RFVP "Enable the experimental RFVP runtime" OFF)
set(_majiro_default OFF)
if((APPLE AND NOT IOS AND NOT CMAKE_SYSTEM_NAME STREQUAL "iOS") OR
   (ANDROID AND CMAKE_ANDROID_ARCH_ABI STREQUAL "arm64-v8a"))
    set(_majiro_default ${AETHERKIRI_RUNTIMES_DEFAULT})
endif()
option(AETHERKIRI_ENABLE_MAJIRO "Enable the native Majiro runtime" ${_majiro_default})
unset(_majiro_default)
option(AETHERKIRI_ENABLE_SOFTPAL_RUNTIME "Enable the SoftPal runtime" OFF)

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
# These providers share the KiriKiri host. NeXAS uses its movie backend.
foreach(_aetherkiri_runtime IN ITEMS ARTEMIS_RUNTIME CATSYSTEM2 NEXAS)
    if(AETHERKIRI_ENABLE_${_aetherkiri_runtime} AND NOT AETHERKIRI_ENABLE_KRKR2)
        set(_capability "the KiriKiri host")
        if(_aetherkiri_runtime STREQUAL "NEXAS")
            set(_capability "KiriKiri movie playback")
        endif()
        message(FATAL_ERROR
            "${_aetherkiri_runtime} requires ${_capability}. Set AETHERKIRI_ENABLE_KRKR2=ON "
            "or AETHERKIRI_ENABLE_${_aetherkiri_runtime}=OFF.")
    endif()
endforeach()

# QLIE has its own text renderer and can run without KiriKiri.
foreach(_aetherkiri_runtime IN ITEMS QLIE NEXAS)
    if(AETHERKIRI_ENABLE_${_aetherkiri_runtime})
        if(WEB OR EMSCRIPTEN)
            message(FATAL_ERROR "${_aetherkiri_runtime} requires a native target. "
                "Set AETHERKIRI_ENABLE_${_aetherkiri_runtime}=OFF for Web.")
        endif()
        if(NOT BUILD_GODOT_EXTENSION OR NOT BUILD_ENGINE_API)
            message(FATAL_ERROR "${_aetherkiri_runtime} requires BUILD_GODOT_EXTENSION=ON and BUILD_ENGINE_API=ON. "
                "Alternatively set AETHERKIRI_ENABLE_${_aetherkiri_runtime}=OFF.")
        endif()
    endif()
endforeach()

set(_aetherkiri_enabled_runtimes "")
foreach(_aetherkiri_runtime IN ITEMS
        KRKR2 ARTEMIS_RUNTIME CATSYSTEM2 WA2 ONSCRIPTER SYSTEMNNN SHIINARIO SYSTEM3 XSYSTEM35
        XSYSTEM4 SIGLUS MAGES CMVS MINORI ENTISGLS BGI SYSTEMC KAGUYA ESCUDE YURIS ADVHD
        EXHIBIT FLASH TYRANO RENPY N2SYSTEM LIVEMAKER RFVP SOFTPAL_RUNTIME MAJIRO NEXAS QLIE LUCA)
    if(AETHERKIRI_ENABLE_${_aetherkiri_runtime})
        list(APPEND _aetherkiri_enabled_runtimes ${_aetherkiri_runtime})
    endif()
endforeach()
message(STATUS "Enabled runtimes: ${_aetherkiri_enabled_runtimes}")
unset(_aetherkiri_enabled_runtimes)
unset(_aetherkiri_runtime)
