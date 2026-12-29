set work /work
set pdk /asap7
set top groq_native_lmem
set tech asap7
set period 2.00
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
if {$count!=16} {error "macro count changed"}
puts "ASAP7_SRAM_FLOORPLAN macros=$count die_w=$side die_h=$height"
set_dont_use {*x1p*_ASAP7* *xp*_ASAP7* SDF* ICG*}
set_routing_layers -signal M2-M7 -clock M4-M7
set_global_routing_layer_adjustment M2-M7 0.25
set block [ord::get_db_block]
foreach {key old source} {
    drv_local_sel_0_7 group_ecc_12_out trunk_1_2_out
    u_rd_agu/_1545_ group_ecc_80_out agu_clk_out
} {
    set pin [[$block findInst $key] findITerm CLK]
    if {[[$pin getNet] getName] ne $old} {error "wrong old branch $key"}
    set parent [$block findNet $source]
    if {[$parent getSigType] ne "CLOCK"} {error "wrong source $source"}
    $pin disconnect
    $pin connect $parent
    puts "REBRANCH $key $old $source"
}
check_placement
set_propagated_clock [all_clocks]
puts "NATIVE_CHECKPOINT LPU MEM selective launch branch after 1144 clock taps"
global_route -guide_file $work/route.guide -congestion_iterations 40 -allow_congestion -verbose
estimate_parasitics -global_routing
report_checks -corner ss -path_delay max -sort_by_slack -group_count 4096 -endpoint_count 10 -format summary -digits 4 > /work/tail.rpt
source /work/metrics.tcl
