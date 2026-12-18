# OpenROAD 2.0 physical implementation (P&R + CTS + Global Route + Post-Route STA & Power)
# Supports both IHP SG13G2 (130nm, TT/SS/FF multi-corner) and Nangate45 (45nm, TT).
# Environment: OR_TECH (sg13 | nangate45), OR_TOP, OR_NETLIST, OR_OUT, OR_PERIOD_NS, OR_UTIL
set_thread_count 2
set tech $::env(OR_TECH)
set top $::env(OR_TOP)
set work $::env(OR_OUT)
set period $::env(OR_PERIOD_NS)
set util 0.45
if {[info exists ::env(OR_UTIL)]} { set util $::env(OR_UTIL) }

if {$tech eq "sg13"} {
    set views $::env(OR_VIEWS)
    set corners $::env(OR_CORNERS)
    read_lef $views/sg13g2_tech.lef
    read_lef $views/sg13g2_stdcell.lef
    read_liberty $views/sg13g2_stdcell_typ_1p20V_25C.lib
    read_verilog $::env(OR_NETLIST)
    link_design $top

    # Compute die area from BOTH cell area and IO pin perimeter (prevents PPL-0024 on wide-bus slices)
    set block [ord::get_db_block]
    set dbu [$block getDbUnitsPerMicron]
    set cell_area 0.0
    foreach inst [$block getInsts] {
        set m [$inst getMaster]
        set cell_area [expr {$cell_area + (double([$m getWidth])/$dbu)*(double([$m getHeight])/$dbu)}]
    }
    set num_pins [llength [$block getBTerms]]
    set side_area [expr {ceil(sqrt($cell_area / $util) / 10.0) * 10.0 + 40.0}]
    set side_pins [expr {ceil(($num_pins * 1.25 / 4.0) / 10.0) * 10.0 + 40.0}]
    set side [expr {max(80.0, max($side_area, $side_pins))}]
    set core_area_um2 [expr {($side - 30.0) * ($side - 30.0)}]
    set gp_dens [expr {min(0.65, max(0.25, $cell_area / $core_area_um2 + 0.12))}]
    initialize_floorplan -site CoreSite -die_area [list 0 0 $side $side] \
        -core_area [list 15 15 [expr {$side-15}] [expr {$side-15}]]
    source $views/make_tracks.tcl
    source $views/setRC.tcl
    add_global_connection -net VDD -pin_pattern {^(VDD!?|VDDARRAY!)$} -power
    add_global_connection -net VSS -pin_pattern {^VSS!?$} -ground
    global_connect

    create_clock -name core -period $period [get_ports clk]
    set inputs {}
    foreach p [all_inputs] {
        set n [get_full_name $p]
        if {$n ne "clk" && $n ne "rst_n"} { lappend inputs $p }
    }
    set_input_delay -clock core [expr {$period * 0.10}] $inputs
    set_driving_cell -lib_cell sg13g2_buf_2 $inputs
    set_output_delay -clock core [expr {$period * 0.10}] [all_outputs]
    set_load 0.01 [all_outputs]
    if {[llength [get_ports -quiet rst_n]] > 0} {
        set_false_path -from [get_ports rst_n]
        set_case_analysis 1 [get_ports rst_n]
    }
    repair_tie_fanout sg13g2_tiehi/L_HI
    repair_tie_fanout sg13g2_tielo/L_LO
    set_routing_layers -signal Metal2-Metal5 -clock Metal3-Metal5
    set_global_routing_layer_adjustment Metal2-Metal5 0.05
    place_pins -hor_layers Metal3 -ver_layers Metal2
    global_placement -density $gp_dens -timing_driven
    estimate_parasitics -placement
    repair_design -slew_margin 10 -cap_margin 10 -max_wire_length 230
    detailed_placement
    clock_tree_synthesis -buf_list {sg13g2_buf_4 sg13g2_buf_8 sg13g2_buf_16} -root_buf sg13g2_buf_16
    detailed_placement
    set_propagated_clock [get_clocks core]
    estimate_parasitics -placement
set repair_tns 25
if {[info exists ::env(OR_REPAIR_TNS)]} { set repair_tns $::env(OR_REPAIR_TNS) }
if {$repair_tns > 0} {
    repair_timing -setup -max_passes 2 -repair_tns $repair_tns
}
    repair_timing -hold -hold_margin 0.03 -max_buffer_percent 10
    detailed_placement
    check_placement
    global_route -guide_file $work/route.guide -congestion_iterations 40 -allow_congestion
    estimate_parasitics -global_routing
} elseif {$tech eq "nangate45"} {
    set platform $::env(OR_PLATFORM)
    read_lef $platform/NangateOpenCellLibrary.tech.lef
    read_lef $platform/NangateOpenCellLibrary.macro.mod.lef
    read_liberty $platform/NangateOpenCellLibrary_typical.lib
    read_verilog $::env(OR_NETLIST)
    link_design $top

    set block [ord::get_db_block]
    set dbu [$block getDbUnitsPerMicron]
    set cell_area 0.0
    foreach inst [$block getInsts] {
        set m [$inst getMaster]
        set cell_area [expr {$cell_area + (double([$m getWidth])/$dbu)*(double([$m getHeight])/$dbu)}]
    }
    set num_pins [llength [$block getBTerms]]
    set side_area [expr {ceil(sqrt($cell_area / $util) / 5.0) * 5.0 + 20.0}]
    set side_pins [expr {ceil(($num_pins * 0.45 / 4.0) / 5.0) * 5.0 + 20.0}]
    set side [expr {max(40.0, max($side_area, $side_pins))}]
    set core_area_um2 [expr {($side - 16.0) * ($side - 16.0)}]
    set gp_dens [expr {min(0.65, max(0.25, $cell_area / $core_area_um2 + 0.12))}]
    initialize_floorplan -site FreePDK45_38x28_10R_NP_162NW_34O \
        -die_area [list 0 0 $side $side] -core_area [list 8 8 [expr {$side-8}] [expr {$side-8}]]
    source $platform/make_tracks.tcl
    source $platform/setRC.tcl
    add_global_connection -net VDD -inst_pattern .* -pin_pattern {^VDD$} -power
    add_global_connection -net VSS -inst_pattern .* -pin_pattern {^VSS$} -ground
    global_connect

    create_clock -name core -period $period [get_ports clk]
    set inputs {}
    foreach p [all_inputs] {
        set n [get_full_name $p]
        if {$n ne "clk" && $n ne "rst_n"} { lappend inputs $p }
    }
    set_input_delay -clock core [expr {$period * 0.10}] $inputs
    set_driving_cell -lib_cell BUF_X1 $inputs
    set_output_delay -clock core [expr {$period * 0.10}] [all_outputs]
    set_load 5 [all_outputs]
    if {[llength [get_ports -quiet rst_n]] > 0} {
        set_false_path -from [get_ports rst_n]
        set_case_analysis 1 [get_ports rst_n]
    }
    repair_tie_fanout -separation 1 LOGIC0_X1/Z
    repair_tie_fanout -separation 1 LOGIC1_X1/Z
    set_routing_layers -signal metal2-metal8 -clock metal3-metal8
    place_pins -hor_layers metal3 -ver_layers metal4
    global_placement -density $gp_dens -timing_driven
    estimate_parasitics -placement
    repair_design
    detailed_placement
    clock_tree_synthesis -root_buf BUF_X4 -buf_list {BUF_X4 BUF_X8}
    detailed_placement
    set_propagated_clock [get_clocks core]
    estimate_parasitics -placement
set repair_tns 25
if {[info exists ::env(OR_REPAIR_TNS)]} { set repair_tns $::env(OR_REPAIR_TNS) }
if {$repair_tns > 0} {
    repair_timing -setup -max_passes 2 -repair_tns $repair_tns
}
    repair_timing -hold -hold_margin 0.01 -max_buffer_percent 10
    detailed_placement
    check_placement
    global_route -guide_file $work/route.guide -congestion_iterations 40 -allow_congestion
    estimate_parasitics -global_routing
} else {
    error "Unknown OR_TECH=$tech"
}

puts "=== OR_METRICS_BEGIN top=$top tech=$tech die_side_um=$side period_ns=$period ==="
report_design_area
report_worst_slack -max -digits 4
report_worst_slack -min -digits 4
report_tns -digits 4
report_checks -path_delay max -digits 4
set_power_activity -global -activity 0.15 -duty 0.5
report_power -digits 5
puts "=== OR_METRICS_END ==="

write_db $work/global.odb
write_sdc $work/global.sdc
write_verilog $work/routed_netlist.v
puts "OPENROAD_DONE top=$top tech=$tech"
exit
