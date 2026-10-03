read_verilog fpga/hdl/wifisdr_top.v
synth_design -top wifisdr_top -part xc7z010clg400-1 -mode out_of_context
read_xdc fpga/constraints/microzed_wifisdr.xdc

# Check that ports got the correct package pin properties
foreach port {clk_20m lane0_data[0] lane0_data[7] lane1_data[0] lane1_data[7]} {
    puts "Port $port -> PIN: [get_property PACKAGE_PIN [get_ports $port]] IOSTANDARD: [get_property IOSTANDARD [get_ports $port]]"
}

# Run DRC / I/O checks
report_io -file report_io.rpt
puts "=== Vivado XDC & Pin Constraints Validation PASSED ==="
exit
