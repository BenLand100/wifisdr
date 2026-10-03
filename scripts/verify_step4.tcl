# ==============================================================================
# Step 4 Verification: Synthesize WiFiSDR AXI-Stream Processing Core
# ==============================================================================

read_verilog [glob fpga/hdl/*.v]

synth_design -top wifisdr_axis_top -part xc7z010clg400-1 -mode out_of_context

report_utilization -file report_step4_utilization.rpt
report_timing_summary -file report_step4_timing.rpt

puts "=== Step 4 Synthesis Check PASSED ==="
exit
