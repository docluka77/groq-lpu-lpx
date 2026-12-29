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
# Split the two codeword rows into local driver groups, retain SRAM/control CTS.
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
    if {[[$inst getMaster] getName] ne "DFFHQNx1_ASAP7_75t_R"} {continue}
    set pin [$inst findITerm CLK]
    lassign [$pin getAvgXY] ok x y
    if {!$ok || [[$pin getNet] getSigType] ne "CLOCK"} {error "unplaced or unclocked FF"}
    set r [expr {$y<300000?0:1}]
    dict lappend rows [list $r [expr {$x/80000}] [expr {$x/40000}] [expr {$y/40000}]] $pin
    incr total
}
if {$total!=576} {error "codeword width changed"}
set root [[$block findBTerm clk] getNet]
set stem [tap $root tap_code_0 15000 310000 BUFx24]
foreach r {0 1} {
    set y [expr {$r==0?220000:455000}]
    set up [expr {$r==0?$stem:$root}]
    for {set i 0} {$i<6} {incr i} {
        if {$r==0 && $i==5} {break}
        set up [tap $up trunk_${r}_$i [expr {42000+$i*80000}] $y BUFx24]
        set spine($r,$i) $up
    }
}
set n 0
dict for {pos group} $rows {
    lassign $pos r col j k
    while {[llength $group]} {
        set sel [lrange $group 0 15]
        set group [lrange $group 16 end]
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
puts "ECC_READ_SINKS $total via $n groups"
detailed_placement
check_placement
set_propagated_clock [all_clocks]
estimate_parasitics -placement
repair_timing -hold -hold_margin 100 -max_buffer_percent 20
detailed_placement
check_placement
puts "NATIVE_CHECKPOINT KV_PIPE localized ECC launch clocks and second GRT"
global_route -guide_file $work/route.guide -congestion_iterations 40 -allow_congestion -verbose
estimate_parasitics -global_routing
report_checks -corner ss -path_delay max -sort_by_slack -group_count 4096 -endpoint_count 10 -format summary -digits 4 > /work/tail.rpt
source /work/metrics.tcl
