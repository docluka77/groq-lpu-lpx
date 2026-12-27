set target_library [list class.db]
set link_library [list * class.db gtech.db]
set search_path [concat [list . "$::env(GROQ_SYN_ROOT)/libraries/syn"] $search_path]
set_host_options -max_cores 1
set_svf -off
set f [open plan.txt r]
set order [split [string trim [read $f]] "\n"]
close $f
set root $::env(SHARD_OUT)
define_design_lib WORK -path $root/work
file mkdir $root/interfaces
file mkdir $root/blocks
file mkdir $root/verilog
proc signature {} {
    set ins [lsort [get_object_name [all_inputs]]]
    set outs [lsort [get_object_name [all_outputs]]]
    return [list $ins $outs]
}
# Work on a temporary, unlinked in-memory copy. Never overwrite source DDC.
foreach item [lrange $order 0 end-1] {
    read_ddc orig/$item.ddc
    current_design $item
    set keys [signature]
    set cells [get_cells -quiet *]
    if {[sizeof_collection $cells]} {
        set_dont_touch $cells false
        remove_cell $cells
    }
    set nets [get_nets -quiet *]
    if {[sizeof_collection $nets]} {remove_net $nets}
    if {[sizeof_collection [get_cells -quiet *]] || $keys ne [signature]} {
        error "cannot materialize interface: $item"
    }
    write -format ddc -output $root/interfaces/$item.ddc
    puts "INTERFACE_READY $item [llength [lindex $keys 0]] [llength [lindex $keys 1]]"
    remove_design -all
}
puts "INTERFACES_COMPLETE"
quit
