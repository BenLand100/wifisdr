cmake_minimum_required(VERSION 3.16)

idf_component_register(
    SRCS
        "src/main.c"
        "src/radio.c"
        "src/capture.c"
        "src/clock_out.c"
        "src/transmit.S"
    INCLUDE_DIRS
        "include"
    REQUIRES
        soc
        esp_hw_support
        hal
)

target_link_options(${COMPONENT_LIB} INTERFACE "-T${CMAKE_CURRENT_SOURCE_DIR}/memory.ld")
