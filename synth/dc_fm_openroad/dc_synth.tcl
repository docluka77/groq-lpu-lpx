# Synopsys Design Compiler (X-2025.06-SP4) synthesis script for upgraded Groq LPU RTL
# Environment variables: DC_TOP, DC_FILES, DC_OUT, DC_PERIOD_NS, DC_PARAMS (optional)
set syn_root $synopsys_root
if {[info exists ::env(GROQ_SYN_ROOT)]} { set syn_root $::env(GROQ_SYN_ROOT) }
set search_path [concat [list . rtl sram_ip "$syn_root/libraries/syn"] $search_path]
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
set native_mem [expr {[info exists ::env(DC_NATIVE_SRAM)] && $::env(DC_NATIVE_SRAM) eq "1"}]
set defines {SYNTHESIS}
if {$native_mem} {lappend defines SYNTH_ASAP7_SRAM}
if {![analyze -format sverilog -define $defines $sv_files]} {exit 1}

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
if {$native_mem} {
    set_dont_touch [get_designs fakeram7_2048x39]
    set blocks [get_cells -hierarchical -filter "ref_name == fakeram7_2048x39"]
    if {![sizeof_collection $blocks]} {error "missing macro pins"}
    puts "NATIVE_MACROS_PRE [sizeof_collection $blocks]"
    set_dont_touch $blocks
    write -format ddc -hierarchy -output "$out_dir/elaborated.ddc"
}
check_design > "$out_dir/check_design.rpt"

# Clock & IO constraints (supports single-clock clk or multi-clock CDC ports)
set clk_list {}
set clock_names {clk core_clk wr_clk rd_clk s_axis_aclk}
if {$top eq "groq_kv_commit"} {set clock_names {clk_i}}
foreach cname $clock_names {
    set cp [get_ports -quiet $cname]
    if {[sizeof_collection $cp] > 0} {
        create_clock -name $cname -period $period $cp
        lappend clk_list $cname
    }
}
if {[llength $clk_list] > 1} {
    set grp_args {}
    foreach cn $clk_list {
        lappend grp_args -group [list $cn]
    }
    eval set_clock_groups -asynchronous $grp_args
}
if {[llength $clk_list] > 0} {
    set prim_clk [lindex $clk_list 0]
    set all_in [all_inputs]
    foreach cname $clk_list {
        set all_in [remove_from_collection $all_in [get_ports -quiet $cname]]
    }
    foreach rname {rst_n raw_rst_n_i wr_rst_n rd_rst_n core_rst_n s_axis_aresetn} {
        set rp [get_ports -quiet $rname]
        if {[sizeof_collection $rp] > 0} {
            set_false_path -from $rp
            set all_in [remove_from_collection $all_in $rp]
        }
    }
    if {[sizeof_collection $all_in] > 0} {
        set_input_delay [expr {$period * 0.10}] -clock $prim_clk $all_in
    }
    set_output_delay [expr {$period * 0.10}] -clock $prim_clk [all_outputs]
}

# Respect a launcher pinned to a single logical CPU.
if {[info exists ::env(OR_CPUS)] && [string is integer -strict $::env(OR_CPUS)]} {
    set_host_options -max_cores 1
} else {
    set_host_options -max_cores 2
}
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
    if {$native_mem} {
        compile -map_effort medium -area_effort none -no_design_rule
    } else {
        compile -map_effort low -area_effort none -no_design_rule
    }
} else {
    compile -map_effort low -area_effort none
}

if {$native_mem} {
    set mapped [get_cells -hierarchical -filter "ref_name == fakeram7_2048x39"]
    puts "NATIVE_MACROS_POST [sizeof_collection $mapped]"
    if {![sizeof_collection $mapped]} {error "no macros after compile"}
    report_reference -hierarchy > "$out_dir/tree.rpt"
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
