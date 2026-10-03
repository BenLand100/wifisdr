#!/usr/bin/env bash
set -e

VIVADO_BIN="/opt/vivado/2026.1/Vivado/bin"

echo "Compiling Verilog files..."
$VIVADO_BIN/xvlog --nolog \
    /opt/vivado/2026.1/data/verilog/src/glbl.v \
    fpga/hdl/wifisdr_cdc_fifo.v \
    fpga/hdl/wifisdr_pll.v \
    fpga/hdl/wifisdr_deserializer.v \
    fpga/hdl/wifisdr_depacker.v \
    fpga/hdl/wifisdr_test_pattern.v \
    fpga/hdl/wifisdr_axis_top.v \
    fpga/tb/tb_wifisdr_pipeline.v

echo "Elaborating design with UNISIM..."
$VIVADO_BIN/xelab --nolog -debug typical \
    -L unisims_ver -L unimacro_ver -L xpm \
    work.tb_wifisdr_pipeline work.glbl -s tb_sim

echo "Running XSim simulation..."
$VIVADO_BIN/xsim --nolog tb_sim -R

echo "Simulation finished successfully!"
