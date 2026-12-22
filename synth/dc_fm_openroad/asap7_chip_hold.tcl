set pdk /asap7
define_corners tt ss
foreach corner {tt ss} {
    foreach family {AO INVBUF OA SEQ SIMPLE} {
        set files [glob $pdk/lib_unpacked/asap7sc7p5t_${family}_RVT_[string toupper $corner]_nldm_*.lib]
        if {[llength $files] != 1} {error "Expected one library for $family/$corner"}
        read_liberty -corner $corner [lindex $files 0]
    }
}
read_db /base/post_cts.odb
source /asap7/setRC.tcl
set_dont_use {*x1p*_ASAP7* *xp*_ASAP7* SDF* ICG*}
read_sdc /base/post_cts.sdc
set_propagated_clock [all_clocks]
set_routing_layers -signal M2-M7 -clock M4-M7
set_global_routing_layer_adjustment M2-M7 0.25
set work /work
puts "CHIP_ECO stage=before_hold"
check_placement
estimate_parasitics -placement
report_worst_slack -max -digits 4
report_worst_slack -min -digits 4
report_tns -digits 4
report_checks -path_delay min -corner ss -sort_by_slack -group_count 100 -format summary -digits 4 > $work/before_ss_min.rpt
puts "CHIP_ECO stage=repair"
repair_timing -hold -hold_margin 25 -max_buffer_percent 8 -verbose
detailed_placement
check_placement
write_db $work/hold.odb
write_sdc $work/hold.sdc
puts "CHIP_ECO stage=after_hold"
estimate_parasitics -placement
report_worst_slack -max -digits 4
report_worst_slack -min -digits 4
report_tns -digits 4
report_checks -path_delay min -corner ss -sort_by_slack -group_count 100 -format summary -digits 4 > $work/after_ss_min.rpt
puts "HOLD_DONE"
exit
