# Start from the full elaborated native cluster, before uniquification and
# mapping. Reuse each specialization and retain the SRAM boundary.
set top groq_native_cluster
set syn_root $::env(GROQ_SYN_ROOT)
set target_library [list class.db]
set link_library [list * class.db gtech.db]
set search_path [concat [list . rtl sram_ip "$syn_root/libraries/syn"] $search_path]
set out_dir $::env(DC_OUT)
set_host_options -max_cores 1
file mkdir $out_dir/blocks
define_design_lib WORK -path $out_dir/work
set_svf "$out_dir/$top.svf"
read_ddc $::env(NATIVE_DDC)
current_design $top
if {![link]} {error "cluster did not link"}
set_dont_touch [get_designs fakeram7_2048x39]
proc check_macro_count {stage} {
    set n [sizeof_collection [get_cells -hierarchical -filter "ref_name == fakeram7_2048x39"]]
    puts "NATIVE_MACROS_${stage} $n"
    if {$n != 944} {error "incorrect native SRAM count"}
}
check_macro_count PRE
set done {}
proc plan {design} {
    global done
    if {$design in $done} {return}
    current_design $design
    set children [get_cells -quiet -filter "is_hierarchical == true" *]
    if {[sizeof_collection $children]} {
        foreach ref [lsort -unique [get_attribute $children ref_name]] {
            if {[string match groq_* $ref]} {plan $ref}
        }
    }
    lappend done $design
}
plan $top
puts "NATIVE_PLAN [llength $done] $done"
if {[llength $done]<25 || [lindex $done end] ne $top} {error "unexpected hierarchy"}
foreach design $done {
    current_design $design
    puts "NATIVE_MAP_BEGIN $design"
    set children [get_cells -quiet -filter "is_hierarchical == true" *]
    foreach_in_collection cell $children {
        set ref [get_attribute $cell ref_name]
        if {[string match groq_* $ref] || $ref eq "fakeram7_2048x39"} {set_dont_touch $cell}
    }
    set cp [get_ports -quiet clk]
    if {[sizeof_collection $cp]} {
        create_clock -name clk -period 100 $cp
        set inputs [remove_from_collection [all_inputs] $cp]
        set reset [get_ports -quiet rst_n]
        if {[sizeof_collection $reset]} {
            set_false_path -from $reset
            set inputs [remove_from_collection $inputs $reset]
        }
        if {[sizeof_collection $inputs]} {set_input_delay 10 -clock clk $inputs}
        set_output_delay 10 -clock clk [all_outputs]
    }
    set_dont_touch_network [all_inputs]
    if {![compile -map_effort medium -area_effort none -no_design_rule]} {
        error "compile failed for $design"
    }
    report_reference > "$out_dir/blocks/$design.ref"
    write -format ddc -output "$out_dir/blocks/$design.ddc"
    if {$design ne $top} {set_dont_touch [get_designs $design]}
    puts "NATIVE_MAP_DONE $design"
}
current_design $top
check_macro_count POST
write -format ddc -hierarchy -output "$out_dir/mapped.ddc"
change_names -rules verilog -hierarchy
write -format verilog -hierarchy -output "$out_dir/${top}_dc.v"
write -format ddc -hierarchy -output "$out_dir/${top}_dc.ddc"
set_svf -off
report_reference -hierarchy > "$out_dir/tree.rpt"
report_area -hierarchy > "$out_dir/area.rpt"
puts "DC_SYNTH_DONE top=$top"
quit
