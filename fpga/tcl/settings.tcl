# ==============================================================================
# WiFiSDR Vivado Project Settings & Parameters
# Target: Xilinx Zynq-7000 MicroZed (XC7Z010 or XC7Z020)
# ==============================================================================

if {![info exists target_part]} {
    set target_part "xc7z010clg400-1"
}

set proj_name        "wifisdr_microzed"
set bd_name          "wifisdr_bd"
set root_dir         [file normalize [file join [file dirname [info script]] "../.."]]
set build_dir        [file join $root_dir "build" "vivado"]
set output_dir       [file join $root_dir "outputs"]
set hdl_dir          [file join $root_dir "fpga" "hdl"]
set constraints_file [file join $root_dir "fpga" "constraints" "microzed_wifisdr.xdc"]

puts "=================================================================="
puts "WiFiSDR Build Configuration"
puts "  Target Part:       $target_part"
puts "  Project Name:      $proj_name"
puts "  Root Directory:    $root_dir"
puts "  Build Directory:   $build_dir"
puts "  Output Directory:  $output_dir"
puts "=================================================================="
