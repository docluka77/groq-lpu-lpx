# Synopsys Design Compiler (X-2025.06-SP4) synthesis script for upgraded Groq LPU RTL
# Environment variables: DC_TOP, DC_FILES, DC_OUT, DC_PERIOD_NS, DC_PARAMS (optional)
set syn_root "/home/heyiran/synopsys-dc/syn/X-2025.06-SP4"
set search_path [list . rtl sram_ip "$syn_root/libraries/syn"]
set target_library [list class.db]
set link_library [list * class.db gtech.db]
set symbol_library [list class.sdb]

set top $::env(DC_TOP)
set out_dir $::env(DC_OUT)
set period $::env(DC_PERIOD_NS)
file mkdir $out_dir
define_design_lib WORK -path "$out_dir/work"

if {[info exists ::env(DC_SVF)] && $::env(DC_SVF) eq "1"} {
    set_svf "$out_dir/${top}.svf"
} else {
    set_svf -off
}
set sv_files [split $::env(DC_FILES) " "]
analyze -format sverilog -define {SYNTHESIS} $sv_files

if {[info exists ::env(DC_PARAMS)] && $::env(DC_PARAMS) ne ""} {
    elaborate $top -parameters $::env(DC_PARAMS)
    set cur [get_object_name [current_design]]
    if {$cur ne $top} {
        rename_design $cur $top
    }
} else {
    elaborate $top
}

current_design $top
link
check_design > "$out_dir/check_design.rpt"

# Clock & IO constraints
set clk_ports [get_ports -quiet clk]
if {[sizeof_collection $clk_ports] > 0} {
    create_clock -name core_clk -period $period $clk_ports
    set all_in [remove_from_collection [all_inputs] $clk_ports]
    set rst_ports [get_ports -quiet rst_n]
    if {[sizeof_collection $rst_ports] > 0} {
        set_false_path -from $rst_ports
        set all_in [remove_from_collection $all_in $rst_ports]
    }
    set_input_delay [expr {$period * 0.10}] -clock core_clk $all_in
    set_output_delay [expr {$period * 0.10}] -clock core_clk [all_outputs]
}

set_host_options -max_cores 2
if {[info exists ::env(DC_KEEP_HIER)] && $::env(DC_KEEP_HIER) ne ""} {
    foreach leaf [split $::env(DC_KEEP_HIER) " "] {
        if {$leaf eq ""} { continue }
        current_design $leaf
        set_dont_touch_network [all_inputs]
        compile -map_effort low -area_effort none -no_design_rule
        set_dont_touch [get_designs $leaf]
    }
    current_design $top
}
if {[info exists ::env(DC_FAST_MAP)] && $::env(DC_FAST_MAP) eq "1"} {
    # Fast structural + DesignWare mapping without 1990s class.db fanout/DRC buffering loops
    set_dont_touch_network [all_inputs]
    compile -map_effort low -area_effort none -no_design_rule
} else {
    compile -map_effort low -area_effort none
}

report_qor > "$out_dir/qor.rpt"
report_area -hierarchy > "$out_dir/area.rpt"
report_timing -max_paths 5 -transition_time -nets -capacitance > "$out_dir/timing.rpt"
report_power > "$out_dir/power.rpt"
report_reference > "$out_dir/reference.rpt"

change_names -rules verilog -hierarchy
write -format verilog -hierarchy -output "$out_dir/${top}_dc.v"
write -format ddc -hierarchy -output "$out_dir/${top}_dc.ddc"
write_sdc "$out_dir/${top}_dc.sdc"

puts "DC_SYNTH_DONE top=$top"
quit
