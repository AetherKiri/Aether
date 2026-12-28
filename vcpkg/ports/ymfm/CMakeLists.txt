cmake_minimum_required(VERSION 3.16)
project(ymfm LANGUAGES CXX)

add_library(ymfm STATIC src/ymfm_opn.cpp src/ymfm_adpcm.cpp src/ymfm_ssg.cpp)
target_compile_features(ymfm PUBLIC cxx_std_17)
set_target_properties(ymfm PROPERTIES POSITION_INDEPENDENT_CODE ON)
target_include_directories(ymfm PUBLIC "$<INSTALL_INTERFACE:include/ymfm>")
install(TARGETS ymfm EXPORT ymfmTargets ARCHIVE DESTINATION lib)
install(FILES src/ymfm.h src/ymfm_opn.h src/ymfm_adpcm.h src/ymfm_ssg.h src/ymfm_fm.h src/ymfm_fm.ipp
        DESTINATION include/ymfm)
install(EXPORT ymfmTargets NAMESPACE ymfm:: FILE ymfm-config.cmake DESTINATION lib/cmake/ymfm)
