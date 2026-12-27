# Isolated child interfaces are for technology mapping only. The final
# netlist contains one real implementation of every design.
set target_library [list class.db]
set link_library [list * class.db gtech.db]
set search_path [concat [list . "$::env(GROQ_SYN_ROOT)/libraries/syn"] $search_path]
set_host_options -max_cores 1
set root $::env(SHARD_OUT)
set intfs $::env(SHARD_IF)
file mkdir $root/work $root/verilog $root/blocks $root/guidance
define_design_lib WORK -path $root/work
set f [open plan.txt r]
set order [split [string trim [read $f]] "\n"]
close $f
set_svf -off
foreach design [lrange $order $::env(FIRST) $::env(LAST)] {
    puts "SHARD_BEGIN $design"
    set pos [lsearch -exact $order $design]
    if {$pos==20} {error "map Dragonfly in its own session"}
    if {$pos < 20} {
        set input $::env(NATIVE_BLOCKS)/$design.ddc
    } else {
        set input orig/$design.ddc
        set_svf $root/guidance/$design.svf
    }
    read_ddc orig/fakeram7_2048x39.ddc
    set_dont_touch [get_designs fakeram7_2048x39]
    for {set i 0} {$i < $pos} {incr i} {
        set sub [lindex $order $i]
        read_ddc $intfs/interfaces/$sub.ddc
        set_dont_touch [get_designs $sub]
    }
    puts "NATIVE_PARTITION_LOAD $design"
    read_ddc $input
    current_design $design
    if {![link]} {error "unresolved reference in $design"}
    puts "NATIVE_PARTITION_LINKED $design"
    if {$pos >= 20} {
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
        set effort medium
        puts "NATIVE_PARTITION_COMPILE design=$design effort=$effort"
        if {![compile -map_effort $effort -area_effort none -no_design_rule]} {
            error "mapping failed for $design"
        }
        write -format ddc -output "$root/blocks/$design.ddc"
    }
    report_reference > "$root/blocks/$design.ref"
    # No -hierarchy here. Include implicit DesignWare implementations
    # and omit explicit child definitions. Reassemble from the manifest.
    write -format verilog -output "$root/verilog/$design.v"
    if {$pos >= 20} {set_svf -off}
    puts "SHARD_DONE $design"
    remove_design -all
}
puts "SHARDS_COMPLETE"
quit
