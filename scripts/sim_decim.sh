#!/usr/bin/env bash
set -euo pipefail

source /opt/vivado/2026.1/Vivado/settings64.sh

cd "$(dirname "$0")/.."
mkdir -p build/xsim
cd build/xsim

xvlog -sv ../../fpga/hdl/wifisdr_decimator.v ../../fpga/tb/tb_wifisdr_decimator.v
xelab tb_wifisdr_decimator -s tb_decim
xsim tb_decim -R
