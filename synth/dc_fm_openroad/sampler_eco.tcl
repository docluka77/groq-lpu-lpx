proc inspect {label} {
    puts "=== $label ==="
    report_design_area
    report_tns -digits 4
    foreach corner {tt ss} {
        foreach delay {max min} {
            set name ${label}_${corner}_${delay}
            set paths [find_timing_paths -corner $corner -path_delay $delay -group_count 100000 -slack_max 0.0]
            puts "COUNT $name [llength $paths]"
            report_checks -corner $corner -path_delay $delay -sort_by_slack -digits 4 -group_count 1
            report_checks -corner $corner -path_delay $delay -format summary -digits 4 -group_count 200 > /work/$name.rpt
        }
    }
}
set pdk /asap7
define_corners tt ss
foreach corner {tt ss} {
    foreach family {AO INVBUF OA SEQ SIMPLE} {
        set files [glob $pdk/lib_unpacked/asap7sc7p5t_${family}_RVT_[string toupper $corner]_nldm_*.lib]
        if {[llength $files] != 1} {error "Expected one library for $family/$corner"}
        read_liberty -corner $corner [lindex $files 0]
    }
}
read_db /base/global.odb
source /asap7/setRC.tcl
set_dont_use {*x1p*_ASAP7* *xp*_ASAP7* SDF* ICG*}
read_sdc /base/global.sdc
set_propagated_clock [all_clocks]
set_routing_layers -signal M2-M7 -clock M4-M7
set_global_routing_layer_adjustment M2-M7 0.25
# The clock ECO is gated by the pre-ECO netlist digest in run_sampler_eco.sh.
set phase $::env(PHASE)
if {$phase eq "fanout"} {
    source /repo/synth/dc_fm_openroad/sampler_fanout.tcl
    check_placement
}
if {$phase eq "ties"} {
    source /repo/synth/dc_fm_openroad/asap7_literal_ties.tcl
    materialize_asap7_ties 1
    global_connect
    detailed_placement
    check_placement
    write_db /work/global.odb
    write_sdc /work/global.sdc
    write_verilog /work/routed_netlist.v
    puts "ECO_DONE"
    exit
}
if {$phase eq "skew"} {
    # One local useful-skew buffer. No change to timing constraints.
    set block [ord::get_db_block]
    set ep [$block findInst _48990_]
    set ck [$ep findITerm CLK]
    set src [$ck getNet]
    puts "Before clock ECO [$ep getName] [$src getName] [$src getSigType]"
    if {[$src getSigType] ne "CLOCK"} {error "not a clock"}
    set buf [odb::dbInst_create $block [[ord::get_db] findMaster BUFx2_ASAP7_75t_R] eco_clk_target]
    set branch [odb::dbNet_create $block eco_target_net]
    $branch setSigType CLOCK
    $buf setLocation {*}[$ep getLocation]
    $buf setPlacementStatus PLACED
    [$buf findITerm A] connect $src
    [$buf findITerm Y] connect $branch
    $ck disconnect
    $ck connect $branch
    global_connect
    detailed_placement
    check_placement
    set_propagated_clock [all_clocks]
}
global_route -guide_file /work/route.guide -congestion_iterations 40 -verbose
estimate_parasitics -global_routing
if {$phase eq "setup1" || $phase eq "setup2"} {
    inspect replay
    global_route -start_incremental
    if {$phase eq "setup1"} {
        repair_timing -setup -max_passes 30 -repair_tns 100 -setup_margin 15 -verbose
    } else {
        repair_timing -setup -max_passes 25 -repair_tns 100 -setup_margin 25 -verbose
    }
    detailed_placement
    global_route -end_incremental
    estimate_parasitics -global_routing
    inspect setup
    if {$phase eq "setup1"} {
        global_route -start_incremental
        repair_timing -hold -hold_margin 15 -max_buffer_percent 30
        detailed_placement
        global_route -end_incremental
        estimate_parasitics -global_routing
        inspect hold
    }
} elseif {$phase in {skew pre_tie_replay tied fanout replay}} {
    inspect final
    report_checks -corner ss -path_delay max -to [get_pins _48990_/D] -format full_clock -digits 4
    report_checks -corner ss -path_delay max -from [get_pins _48990_/CLK] -format summary -digits 4
    report_check_types -max_slew -max_capacitance -violators > /work/limits.rpt
    if {$phase in {fanout replay}} {
        foreach corner {tt ss} {
            report_check_types -corner $corner -max_slew -max_capacitance -digits 4 > /work/worst_$corner.rpt
            report_check_types -corner $corner -max_slew -max_capacitance -violators -digits 4 > /work/limits_$corner.rpt
        }
    }
} else {
    error "Invalid phase"
}
check_placement
set_power_activity -global -activity 0.15 -duty 0.5
report_power -corner tt -digits 5
write_db /work/global.odb
write_verilog /work/routed_netlist.v
write_sdc /work/global.sdc
puts "ECO_DONE"
exit
