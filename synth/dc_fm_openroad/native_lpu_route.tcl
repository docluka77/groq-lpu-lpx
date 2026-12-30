# Replay an audited native four-block LPU with its macro timing.
set_thread_count 2
set pdk /asap7
set work /work
set top groq_native_lpu
set tech asap7
set period 2.00
set side 864
define_corners tt ss
foreach c {tt ss} {
    foreach family {AO INVBUF OA SEQ SIMPLE} {
        set files [glob $pdk/lib_unpacked/asap7sc7p5t_${family}_RVT_[string toupper $c]_nldm_*.lib]
        if {[llength $files]!=1} {error "library ambiguity"}
        read_liberty -corner $c [lindex $files 0]
    }
    read_liberty -corner $c /mem/groq_native_lmem_$c.lib
    read_liberty -corner $c /mxm/mxm_$c.lib
}
read_db /base/floorplan.odb
source $pdk/setRC.tcl
read_sdc /base/floorplan.sdc
set block [ord::get_db_block]
if {[$block getName] ne $top || [llength [$block getInsts]]!=555701} {error "wrong LPU"}
set_dont_use {*x1p*_ASAP7* *xp*_ASAP7* SDF* ICG*}
set_routing_layers -signal M2-M9 -clock M4-M9
set_global_routing_layer_adjustment M2-M9 0.25
proc checkpoint {name} {
    write_db /work/$name.odb
    write_sdc /work/$name.sdc
    puts "LPU_SAVED $name"
}
global_placement -density 0.46 -bin_grid_count 256
checkpoint placed
estimate_parasitics -placement
repair_design
checkpoint sized
detailed_placement
check_placement
checkpoint legal
clock_tree_synthesis -root_buf BUFx8_ASAP7_75t_R \
    -buf_list {BUFx4_ASAP7_75t_R BUFx8_ASAP7_75t_R} -obstruction_aware \
    -sink_clustering_enable -sink_clustering_size 4 -sink_clustering_max_diameter 65
repair_clock_nets -max_wire_length 80
detailed_placement
check_placement
set_propagated_clock [all_clocks]
checkpoint post_cts
estimate_parasitics -placement
report_worst_slack -max -digits 4
report_worst_slack -min -digits 4
report_tns -digits 4
puts "LPU_CTS_DONE"
exit
