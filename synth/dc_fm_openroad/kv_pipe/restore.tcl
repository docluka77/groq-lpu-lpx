set work /work
set pdk /asap7
set top groq_native_kv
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
if {$count!=64} {error "macro count changed"}
puts "ASAP7_SRAM_FLOORPLAN macros=$count die_w=$side die_h=$height"
set_dont_use {*x1p*_ASAP7* *xp*_ASAP7* SDF* ICG*}
set_routing_layers -signal M2-M7 -clock M4-M7
set_global_routing_layer_adjustment M2-M7 0.25
set leaf [$block findInst clkbuf_leaf_6_clk]
set a [$leaf findITerm A]
if {[$a getNet] ne "NULL"} {error "expected one disconnected clock input"}
set best 1e12
lassign [$leaf getLocation] x y
foreach other [$block getInsts] {
    if {![string match clkbuf_leaf_*_clk [$other getName]] || $other eq $leaf} {continue}
    set parent [[$other findITerm A] getNet]
    if {$parent eq "NULL"} {error "second unconnected clock"}
    lassign [$other getLocation] u v
    set d [expr {abs($x-$u)+abs($y-$v)}]
    if {$d<$best} {set best $d;set near $parent}
}
puts "RESTORE_CLOCK $best [$near getName]"
$a connect $near
$leaf swapMaster [[ord::get_db] findMaster BUFx24_ASAP7_75t_R]
set_propagated_clock [all_clocks]
estimate_parasitics -placement
repair_timing -hold -hold_margin 46 -max_buffer_percent 20
detailed_placement
check_placement
puts "NATIVE_CHECKPOINT KV_PIPE global route with clock repair and second GRT"
global_route -guide_file $work/route.guide -congestion_iterations 40 -allow_congestion -verbose
estimate_parasitics -global_routing
source /work/metrics.tcl
