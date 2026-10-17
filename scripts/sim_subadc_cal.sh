#!/usr/bin/env bash
set -euo pipefail

source /opt/vivado/2026.1/Vivado/settings64.sh

cd "$(dirname "$0")/.."
mkdir -p build/xsim
cd build/xsim

xvlog -sv ../../fpga/hdl/wifisdr_subadc_cal.v ../../fpga/tb/tb_wifisdr_subadc_cal.v
xelab tb_wifisdr_subadc_cal -s tb_subadc
xsim tb_subadc -R
