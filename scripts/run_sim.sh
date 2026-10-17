#!/usr/bin/env bash
# Run the self-checking pipeline testbench with Vivado XSim (real MMCME2 model).
set -e

VIVADO_BIN="${VIVADO_BIN:-/opt/vivado/2026.1/Vivado/bin}"
export PATH="$VIVADO_BIN:$PATH"
GLBL="$(dirname "$VIVADO_BIN")/data/verilog/src/glbl.v"

cd "$(dirname "$0")/.."
SIMDIR=build/xsim
mkdir -p "$SIMDIR"
cd "$SIMDIR"
ROOT=../..

xvlog -sv --nolog -i $ROOT/fpga/hdl "$GLBL" \
    $ROOT/fpga/hdl/async_fifo.v \
    $ROOT/fpga/hdl/snapshot.v \
    $ROOT/fpga/hdl/link_input.v \
    $ROOT/fpga/hdl/link_lane.v \
    $ROOT/fpga/hdl/link_unpack.v \
    $ROOT/fpga/hdl/reorder.v \
    $ROOT/fpga/hdl/wifisdr_subadc_cal.v \
    $ROOT/fpga/hdl/wifisdr_test_pattern.v \
    $ROOT/fpga/hdl/wifisdr_decimator.v \
    $ROOT/fpga/hdl/wifisdr_axis_out.v \
    $ROOT/fpga/hdl/wifisdr_axis_top.v \
    $ROOT/fpga/hdl/wifisdr_pll.v \
    $ROOT/fpga/tb/tb_wifisdr_pipeline.v
xelab --nolog -debug typical -L unisims_ver work.tb_wifisdr_pipeline work.glbl -s tb_sim
xsim --nolog tb_sim -R
