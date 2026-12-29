# Branch directly from clk to the four centrally located page registers.
set parent [[$block findBTerm clk] getNet]
set db [ord::get_db]
foreach y {382 290 198} {
    set cell [odb::dbInst_create $block [$db findMaster BUFx24_ASAP7_75t_R] select_buf_$y]
    set net [odb::dbNet_create $block select_clk_$y]
    $cell setLocation 445000 [expr {$y*1000}]
    $cell setPlacementStatus PLACED
    [$cell findITerm A] connect $parent
    [$cell findITerm Y] connect $net
    $net setSigType CLOCK
    set parent $net
}
foreach name {_6438_ _6439_ _6440_ _6441_} {
    set cell [$block findInst $name]
    if {![string match DFFHQN* [[$cell getMaster] getName]]} {error "not a page register"}
    set pin [$cell findITerm CLK]
    $pin disconnect
    $pin connect $parent
}
detailed_placement
check_placement
set_propagated_clock [all_clocks]
estimate_parasitics -placement
puts "CFG_REPAIR_START"
set_routing_layers -signal M2-M7 -clock M4-M7
set_global_routing_layer_adjustment M2-M7 0.25
check_placement
estimate_parasitics -placement
repair_timing -setup -max_passes 3 -repair_tns 100 -skip_buffer_removal
estimate_parasitics -placement
repair_design -max_wire_length 135 -slew_margin 18 -cap_margin 10
detailed_placement
check_placement
estimate_parasitics -placement
repair_timing -hold -hold_margin 125 -max_buffer_percent 95
detailed_placement
check_placement
estimate_parasitics -placement
report_worst_slack -max -digits 4
report_worst_slack -min -digits 4
