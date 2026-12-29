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
# Distribute clock taps along the select, clamp and spare controls.
set db [ord::get_db]
proc tap {parent name x y master} {
    global block db
    set buf [odb::dbInst_create $block [$db findMaster ${master}_ASAP7_75t_R] $name]
    set net [odb::dbNet_create $block ${name}_out]
    $buf setLocation $x $y
    $buf setPlacementStatus PLACED
    [$buf findITerm A] connect $parent
    [$buf findITerm Y] connect $net
    $net setSigType CLOCK
    return $net
}
set rows {}
set total 0
foreach inst [$block getInsts] {
    set master [[$inst getMaster] getName]
    if {$master eq "fakeram7_2048x39"} {
        set pin [$inst findITerm clk]
    } elseif {[string match DFF* $master] && [regexp {(^drv_local_sel_[0-9]+_[0-9]+|^_515[78]_|^u_(wr|rd)_agu/_[0-9]+_|/_(256[789]|25[789][0-9]|26[012][0-9]|263[0-8])_|/drv_local_sram_[01]_[0-9]+|/_26(39|40)_)$} [$inst getName]]} {
        set pin [$inst findITerm CLK]
    } else {continue}
    lassign [$pin getAvgXY] ok x y
    if {!$ok || [[$pin getNet] getSigType] ne "CLOCK"} {error "unplaced or unclocked FF"}
    set r [expr {$y<145000?0:($y>255000?2:1)}]
    if {[string match "u_*_agu/*" [$inst getName]]} {set r 3}
    dict lappend rows [list $r [expr {$r==3?0:$x/80000}] [expr {$x/40000}] [expr {$y/40000}]] $pin
    incr total
}
if {$total!=1144} {error "read tap count $total"}
set root [[$block findBTerm clk] getNet]
foreach r {0 1 2} {
    set y [lindex {80000 196000 317000} $r]
    set up $root
    for {set i 0} {$i<3} {incr i} {
        set up [tap $up trunk_${r}_$i [expr {39000+$i*80000}] $y BUFx24]
        set spine($r,$i) $up
    }
}
set spine(3,0) [tap $root agu_clk 7500 191000 BUFx24]
set n 0
dict for {pos group} $rows {
    lassign $pos r col j k
    while {[llength $group]} {
        set sel [lrange $group 0 21]
        set group [lrange $group 22 end]
        set sx 0
        set sy 0
        foreach pin $sel {
            lassign [$pin getAvgXY] ok x y
            incr sx $x
            incr sy $y
        }
        set count [llength $sel]
        set net [tap $spine($r,$col) group_ecc_[incr n] [expr {$sx/$count}] [expr {$sy/$count}] BUFx12]
        foreach pin $sel {
            $pin disconnect
            $pin connect $net
        }
    }
}
puts "MEM_READ_SINKS $total via $n groups"
detailed_placement
check_placement
detailed_placement
check_placement
set_propagated_clock [all_clocks]
estimate_parasitics -placement
repair_timing -hold -hold_margin 52 -max_buffer_percent 20
detailed_placement
check_placement
puts "NATIVE_CHECKPOINT LPU MEM global route with 1144 control and SRAM clock taps and second GRT"
global_route -guide_file $work/route.guide -congestion_iterations 40 -allow_congestion -verbose
estimate_parasitics -global_routing
report_checks -corner ss -path_delay max -sort_by_slack -group_count 4096 -endpoint_count 10 -format summary -digits 4 > /work/tail.rpt
source /work/metrics.tcl
