set work /work
set pdk /asap7
set top $::env(OR_TOP)
set tech asap7
set ps 2250
if {[info exists ::env(OR_VIEW_PS)]} {set ps $::env(OR_VIEW_PS)}
if {$ps ni {2000 2250}} {error "unsupported period"}
set period [format %.2f [expr {$ps/1000.0}]]
set_thread_count 2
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
read_sdc /work/bin.sdc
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
if {($top eq "groq_native_kv" && $count==64) || ($top eq "groq_native_lmem" && $count==16)} {
    puts "ASAP7_SRAM_FLOORPLAN macros=$count die_w=$side die_h=$height"
} else {error "invalid memory view"}
set_routing_layers -signal M2-M7 -clock M4-M7
set_global_routing_layer_adjustment M2-M7 0.25
set_propagated_clock [all_clocks]
check_placement
puts "NATIVE_CHECKPOINT Recheck at $ps ps with unchanged 200 ps IO delays and frozen placement"
global_route -guide_file $work/route.guide -congestion_iterations 40 -allow_congestion -verbose
estimate_parasitics -global_routing
write_abstract_lef $work/$top.lef
foreach corner {tt ss} {
    write_timing_model -corner $corner -cell_name $top -library_name ${top}_$corner $work/${top}_$corner.lib
}
puts "MEMORY_ABSTRACT_DONE $top"
source /work/metrics.tcl
