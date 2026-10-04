cmake_minimum_required(VERSION 3.10)
project(SoapyWiFiSDR CXX)

set(CMAKE_CXX_STANDARD 14)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

find_package(SoapySDR "0.8" NO_MODULE REQUIRED)

add_library(SoapyWiFiSDR MODULE
    SoapyWiFiSDR.cpp
    SoapyWiFiSDR.hpp
)

target_link_libraries(SoapyWiFiSDR PRIVATE SoapySDR)

# Install into SoapySDR modules directory
set(SOAPY_SDR_MODULE_DIR "/usr/lib64/SoapySDR/modules0.8")
install(TARGETS SoapyWiFiSDR DESTINATION ${SOAPY_SDR_MODULE_DIR})
