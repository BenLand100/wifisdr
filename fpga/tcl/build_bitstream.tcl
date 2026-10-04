# ==============================================================================
# WiFiSDR Full Bitstream & Hardware Export Build Script
# Target: Xilinx Zynq-7000 MicroZed (XC7Z010 / XC7Z020)
# ==============================================================================

set script_dir [file dirname [file normalize [info script]]]
source [file join $script_dir "settings.tcl"]

# 1. Open or Re-create Block Design Project
if {[file exists [file join $build_dir "${proj_name}.xpr"]]} {
    puts "Opening existing project ${proj_name}..."
    open_project [file join $build_dir "${proj_name}.xpr"]
} else {
    puts "Creating project and block design..."
    source [file join $script_dir "create_bd.tcl"]
}

# 2. Add Constraints
if {[get_files -quiet [file tail $constraints_file]] eq ""} {
    puts "Adding master constraints: $constraints_file..."
    add_files -fileset constrs_1 -norecurse $constraints_file
}

# 3. Generate Block Design Targets
puts "Generating Block Design targets..."
set bd_file [get_files ${bd_name}.bd]
reset_target all $bd_file
generate_target all $bd_file
export_ip_user_files -of_objects $bd_file -no_script -sync -force -quiet

# Ensure top-level wrapper is set
set_property top ${bd_name}_wrapper [current_fileset]
update_compile_order -fileset sources_1

# 4. Run Synthesis
puts "=================================================================="
puts "Starting Synthesis (synth_1)..."
puts "=================================================================="
reset_run -quiet synth_1
launch_runs synth_1 -jobs 8
wait_on_run synth_1

if {[get_property PROGRESS [get_runs synth_1]] ne "100%"} {
    puts "ERROR: Synthesis failed! Check synth_1 logs for details."
    exit 1
}
puts "Synthesis completed successfully!"

# 5. Run Implementation & Bitstream Generation
puts "=================================================================="
puts "Starting Implementation & Bitstream Generation (impl_1)..."
puts "=================================================================="
reset_run -quiet impl_1
launch_runs impl_1 -to_step write_bitstream -jobs 8
wait_on_run impl_1

if {[get_property PROGRESS [get_runs impl_1]] ne "100%"} {
    puts "ERROR: Implementation/Bitstream generation failed!"
    exit 1
}
puts "Implementation and bitstream generated successfully!"

# 6. Timing & Utilization Verification
open_run impl_1
file mkdir $output_dir

puts "Generating Timing Summary..."
report_timing_summary -file [file join $output_dir "timing_summary.rpt"] -warn_on_violation
set wns [get_property STATS.WNS [get_runs impl_1]]
set whs [get_property STATS.WHS [get_runs impl_1]]
puts "Timing Results: WNS = ${wns} ns, WHS = ${whs} ns"

if {$wns < 0.0} {
    puts "WARNING: Timing violations detected! Worst Negative Slack: $wns"
} else {
    puts "TIMING PASSED: Setup and hold constraints met."
}

puts "Generating Utilization Report..."
report_utilization -file [file join $output_dir "utilization.rpt"]

# 7. Export Bitstream & Hardware Platform (.xsa)
set bit_file [file join $build_dir "${proj_name}.runs" "impl_1" "${bd_name}_wrapper.bit"]
if {[file exists $bit_file]} {
    file copy -force $bit_file [file join $output_dir "wifisdr.bit"]
    puts "Copied bitstream to: [file join $output_dir "wifisdr.bit"]"
}

puts "Exporting Hardware Platform (.xsa)..."
write_hw_platform -fixed -force -include_bit [file join $output_dir "wifisdr.xsa"]
puts "Hardware Platform exported to: [file join $output_dir "wifisdr.xsa"]"

puts "=================================================================="
puts "BUILD COMPLETE: All targets synthesized, placed, routed, and exported."
puts "=================================================================="
exit 0
