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

xvlog --nolog "$GLBL" \
    $ROOT/fpga/hdl/wifisdr_pll.v \
    $ROOT/fpga/hdl/wifisdr_sfifo.v \
    $ROOT/fpga/hdl/wifisdr_lane_rx.v \
    $ROOT/fpga/hdl/wifisdr_deserializer.v \
    $ROOT/fpga/hdl/wifisdr_depacker.v \
    $ROOT/fpga/hdl/wifisdr_test_pattern.v \
    $ROOT/fpga/hdl/wifisdr_axis_out.v \
    $ROOT/fpga/hdl/wifisdr_axis_top.v \
    $ROOT/fpga/tb/tb_wifisdr_pipeline.v
xelab --nolog -debug typical -L unisims_ver work.tb_wifisdr_pipeline work.glbl -s tb_sim
xsim --nolog tb_sim -R
