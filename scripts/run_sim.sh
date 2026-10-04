#!/usr/bin/env bash
set -e

VIVADO_BIN="/opt/vivado/2026.1/Vivado/bin"

if command -v xvlog &>/dev/null; then
    echo "Running simulation with Vivado XSim..."
    xvlog --nolog \
        fpga/hdl/wifisdr_cdc_fifo.v \
        fpga/hdl/wifisdr_pll.v \
        fpga/hdl/wifisdr_deserializer.v \
        fpga/hdl/wifisdr_depacker.v \
        fpga/hdl/wifisdr_test_pattern.v \
        fpga/hdl/wifisdr_axis_top.v \
        fpga/tb/tb_wifisdr_pipeline.v
    xelab --nolog -debug typical -L unisims_ver work.tb_wifisdr_pipeline -s tb_sim
    xsim --nolog tb_sim -R
else
    echo "Running simulation with Icarus Verilog (iverilog)..."
    iverilog -g2012 -o /tmp/tb_sim \
        fpga/tb/sim_pll.v \
        fpga/hdl/wifisdr_cdc_fifo.v \
        fpga/hdl/wifisdr_deserializer.v \
        fpga/hdl/wifisdr_depacker.v \
        fpga/hdl/wifisdr_test_pattern.v \
        fpga/hdl/wifisdr_axis_top.v \
        fpga/tb/tb_wifisdr_pipeline.v
    vvp /tmp/tb_sim
fi
