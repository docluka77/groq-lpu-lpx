set work /work
set pdk /asap7
set top groq_native_kv
set tech asap7
set period 2.00
set_thread_count 4
define_corners tt ss
foreach corner {tt ss} {
    foreach family {AO INVBUF OA SEQ SIMPLE} {
        set files [glob $pdk/lib_unpacked/asap7sc7p5t_${family}_RVT_[string toupper $corner]_nldm_*.lib]
        if {[llength $files]!=1} {error "ambiguous $family/$corner library"}
        read_liberty -corner $corner [lindex $files 0]
    }
    set suffix [expr {$corner eq "tt" ? "" : "_ss"}]
    read_liberty -corner $corner $pdk/lib_unpacked/fakeram7_2048x39${suffix}.lib
}
read_db /base/global.odb
source $pdk/setRC.tcl
read_sdc /base/global.sdc
set block [ord::get_db_block]
if {[$block getName] ne $top} {error "wrong top"}
set dbu [$block getDbUnitsPerMicron]
set area [$block getDieArea]
set side [expr {double([$area dx])/$dbu}]
set height [expr {double([$area dy])/$dbu}]
set count 0
foreach inst [$block getInsts] {
    if {[[$inst getMaster] getName] eq "fakeram7_2048x39"} {incr count}
}
if {$count!=64} {error "macro count changed"}
puts "ASAP7_SRAM_FLOORPLAN macros=$count die_w=$side die_h=$height"
set_dont_use {*x1p*_ASAP7* *xp*_ASAP7* SDF* ICG*}
set_routing_layers -signal M2-M7 -clock M4-M7
set_global_routing_layer_adjustment M2-M7 0.25
set_propagated_clock [all_clocks]
estimate_parasitics -placement
repair_timing -hold -hold_margin 105 -max_buffer_percent 20
detailed_placement
check_placement
puts "NATIVE_CHECKPOINT KV global route with hold ECO and second GRT"
global_route -guide_file $work/route.guide -congestion_iterations 40 -allow_congestion -verbose
estimate_parasitics -global_routing
source /work/metrics.tcl
