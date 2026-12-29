# Link mapped cells without resynthesizing them. One cut per parent tier.
source settings.tcl
set_host_options -max_cores 1
set search_path [concat [list . "$::env(GROQ_SYN_ROOT)/libraries/syn"] $search_path]
set target_library [list class.db]
set link_library [list * class.db gtech.db]
define_design_lib WORK -path ./work
read_verilog ../native_fakeram_bb.v
read_verilog mapped.v
current_design $top
if {![link]} {error "link failed for $top"}
set count [sizeof_collection [get_cells -hierarchical -filter "ref_name == fakeram7_2048x39" *]]
puts "PREFETCH_LINKED_MACROS $count"
if {$count != $nram} {error "SRAM loss"}
set total 0
if {$child ne ""} {
    set total [sizeof_collection [get_cells -hierarchical -filter "ref_name == $child" *]]
}
puts "PREFETCH_LINKED_CHILDREN $total"
if {$total != $ncut} {error "hierarchy loss"}
redirect -file checks.rpt {set ok [check_design]}
puts "PREFETCH_CHECK_DESIGN $ok"
puts "PREFETCH_LINK_DONE $top"
exit
