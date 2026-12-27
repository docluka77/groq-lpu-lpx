set target_library [list class.db]
set link_library [list * class.db gtech.db]
set root $::env(SHARD_OUT)
set intfs $::env(SHARD_IF)
set src $::env(NATIVE_SRC)
set search_path [concat [list . "$src/rtl" "$src/sram_ip" "$::env(GROQ_SYN_ROOT)/libraries/syn"] $search_path]
set_host_options -max_cores 1
file mkdir $root/work $root/verilog $root/blocks $root/guidance
define_design_lib WORK -path $root/work
set f [open plan.txt r]
set order [split [string trim [read $f]] "\n"]
close $f
set design [lindex $order 20]
set core [lindex $order 17]
set wrapper groq_native_lpu_link
if {$design ne "groq_dragonfly_8chip_cluster_0_0_0"} {error "specialization drift"}
puts "SHARD_BEGIN $design"
set_svf $root/guidance/$design.svf
set rtl [list "$src/rtl/groq_pkg.sv" "$src/rtl/groq_pcie_c2c_dma.sv" "$src/rtl/groq_c2c_serdes_pcs.sv" tap/lpu_port.sv tap/adapter.sv tap/interconnect.sv]
if {![analyze -format sverilog -define {SYNTHESIS SYNTH_ASAP7_SRAM} $rtl]} {error "read"}
elaborate groq_dragonfly_8chip_cluster -parameters {P_LOCAL_FILL=0,P_SNAPSHOT=0,P_WEST_EJECT=0}
set cur [get_object_name [current_design]]
if {$cur ne $design} {rename_design $cur $design}
set one [get_designs groq_native_lpu_link*]
set impl [get_designs groq_lpu_top*]
if {[sizeof_collection $one]!=1 || [sizeof_collection $impl]!=1} {error "missing LPU instance"}
if {[get_object_name $one] ne $wrapper} {rename_design [get_object_name $one] $wrapper}
if {[get_object_name $impl] ne $core} {rename_design [get_object_name $impl] $core}
current_design $design
if {![link]} {error "unresolved interface"}
write -format ddc -output $root/inner.ddc
current_design $wrapper
set child [get_cells u_core]
foreach_in_collection part [get_cells *] {
    puts "ADAPTER_CELL [get_object_name $part] [get_attribute $part ref_name]"
}
# The DC database includes constant sources in get_cells. Check the
# real instance by name and reference. The gate auditor independently
# checks every literal and passthrough and rejects all other instances.
if {[sizeof_collection $child]!=1 || [get_attribute $child ref_name] ne $core} {
    puts "BAD_LPU_REFERENCE"; exit 1
}
set_dont_touch [get_designs $core]
set_dont_touch $child
report_reference > $root/blocks/$wrapper.ref
write -format verilog -output $root/verilog/$wrapper.v
puts "ADAPTER_EXPORTED $core [sizeof_collection [all_inputs]] [sizeof_collection [all_outputs]]"
set_dont_touch $child false
set_dont_touch [get_designs $core] false
remove_cell $child
set nets [get_nets -quiet *]
if {[sizeof_collection $nets]} {remove_net $nets}
# Preserve the internal disconnected Logic0 source in this temporary
# mapping interface. A completely empty interface changes DC timing
# treatment of this very wide child. No such DDC enters the final gates.
set residual [get_cells -quiet *]
if {[sizeof_collection $residual]!=1} {puts "UNEXPECTED_RESIDUAL"; exit 1}
foreach_in_collection c $residual {
    set type [get_attribute $c ref_name]
    puts "TEMPORARY_CELL [get_object_name $c] $type"
    if {$type ne "**logic_0**"} {puts "RESIDUAL_CELL"; exit 1}
}
write -format ddc -output $root/interface.ddc
remove_design -all
foreach index {2 18 19} {
    set sub [lindex $order $index]
    read_ddc $intfs/interfaces/$sub.ddc
    set_dont_touch [get_designs $sub]
}
read_ddc $root/interface.ddc
set_dont_touch [get_designs $wrapper]
read_ddc $root/inner.ddc
current_design $design
if {![link]} {error "link"}
set cells [get_cells -filter "is_hierarchical == true" *]
foreach_in_collection cell $cells {
    set sub [get_attribute $cell ref_name]
    if {[string match groq_* $sub]} {set_dont_touch $cell}
}
if {[sizeof_collection [get_cells -filter "ref_name == $wrapper" *]]!=8} {error "expected eight LPUs"}
create_clock -name clk -period 100 [get_ports clk]
set inputs [remove_from_collection [all_inputs] [get_ports {clk rst_n}]]
set_false_path -from [get_ports rst_n]
set_input_delay 10 -clock clk $inputs
set_output_delay 10 -clock clk [all_outputs]
set_dont_touch_network [all_inputs]
puts "NATIVE_PARTITION_COMPILE design=$design effort=medium"
if {![compile -map_effort medium -area_effort none -no_design_rule]} {error "compile"}
write -format ddc -output $root/blocks/$design.ddc
report_reference > $root/blocks/$design.ref
write -format verilog -output $root/verilog/$design.v
set_svf -off
puts "SHARD_DONE $design"
puts "SHARDS_COMPLETE"
quit
