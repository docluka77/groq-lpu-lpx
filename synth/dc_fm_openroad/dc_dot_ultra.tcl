# Standalone front-end equivalence target. class.db is an example library.
# Preserve both DOT register stages. No false paths, multicycles or retiming.
set_host_options -max_cores 1
set lib "$::env(GROQ_SYN_ROOT)/libraries/syn"
set search_path [concat [list . $lib] $search_path]
set target_library [list class.db]
set synthetic_library [list dw_foundation.sldb]
set link_library [list * class.db gtech.db dw_foundation.sldb]
set top groq_mxfp8_nvfp4_dot_engine
define_design_lib WORK -path ./dc/work
set_svf ./dc/dot.svf
analyze -format sverilog -define {SYNTHESIS} dot.sv
elaborate $top -parameters P_LANES=16
set cur [get_object_name [current_design]]
if {$cur ne $top} { rename_design $cur $top }
current_design $top
link
check_design > dc/check_design.rpt
create_clock -name clk -period 1.2 [get_ports clk]
set_input_delay 0.12 -clock clk [remove_from_collection [all_inputs] [get_ports clk]]
set_output_delay 0.12 -clock clk [all_outputs]
# Keep the four sign-conversion banks recommended by analyze_points
# separate from the reduction. Leave the adds and multipliers available
# for normal datapath extraction and rebalancing.
# Preserve the original 164 register bits for one-to-one point accounting.
set_app_var compile_enable_register_merging false
set dot_ops {}
foreach op {sub_207 sub_218 sub_229 sub_234} {
    lappend dot_ops $op
    for {set lane 2} {$lane <= 16} {incr lane} {
        lappend dot_ops ${op}_I$lane
    }
}
set dot_cells [get_cells $dot_ops]
if {[sizeof_collection $dot_cells] != 64} {
    puts "Error: expected 64 DOT sign operators before compile_ultra"
    exit 1
}
set_verification_priority $dot_cells
puts "DOT_SVP_OPERATORS=[sizeof_collection $dot_cells]"
compile_ultra
report_qor > dc/qor.rpt
report_area > dc/area.rpt
report_reference > dc/reference.rpt
report_timing -max_paths 5 -transition_time -nets -capacitance > dc/timing.rpt
change_names -rules verilog -hierarchy
write -format verilog -hierarchy -output dc/dot.v
write -format ddc -hierarchy -output dc/dot.ddc
write_sdc dc/dot.sdc
set_svf -off
puts "DOT_DC_ULTRA_WRITTEN"
quit
