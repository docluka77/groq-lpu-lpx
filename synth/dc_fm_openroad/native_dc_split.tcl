set target_library [list class.db]
set link_library [list * class.db gtech.db]
set search_path [concat [list . "$::env(GROQ_SYN_ROOT)/libraries/syn"] $search_path]
set_host_options -max_cores 1
define_design_lib WORK -path work
set_svf -off
read_ddc $::env(NATIVE_DDC)
set f [open plan.txt r]
set order [split [string trim [read $f]] "\n"]
close $f
lappend order fakeram7_2048x39
foreach item $order {
    if {[sizeof_collection [get_designs -quiet $item]]!=1} {error "no DDC for $item"}
    write -format ddc -output "orig/$item.ddc" $item
    puts "EXTRACT $item"
}
puts "DC_SPLIT_DONE"
quit
