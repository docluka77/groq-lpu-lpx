set snapshot $::env(SNAPSHOT)
set_thread_count 1
set pdk /asap7
set top groq_native_imem
set tech asap7
set work /work
set period 2.00
set parent [expr {[info exists ::env(OR_IMEM_PARENT)] && $::env(OR_IMEM_PARENT) eq "1"}]
set macro [expr {$parent ? "groq_native_slot" : "fakeram7_2048x39"}]
set expected [expr {$parent ? 8 : 512}]
define_corners tt ss
foreach corner {tt ss} {
    foreach family {AO INVBUF OA SEQ SIMPLE} {
        set files [glob $pdk/lib_unpacked/asap7sc7p5t_${family}_RVT_[string toupper $corner]_nldm_*.lib]
        if {[llength $files]!=1} {error "ambiguous $family/$corner library"}
        read_liberty -corner $corner [lindex $files 0]
    }
    if {$parent} {read_liberty -corner $corner /views/slot_$corner.lib}
    set suffix [expr {$corner eq "tt" ? "" : "_ss"}]
    read_liberty -corner $corner $pdk/lib_unpacked/fakeram7_2048x39${suffix}.lib
}
read_db /base/$snapshot.odb
source $pdk/setRC.tcl
read_sdc /base/$snapshot.sdc
set block [ord::get_db_block]
if {[$block getName] ne $top} {error "wrong top"}
set dbu [$block getDbUnitsPerMicron]
set area [$block getDieArea]
set side [expr {double([$area dx])/$dbu}]
set height [expr {double([$area dy])/$dbu}]
set count 0
foreach inst [$block getInsts] {
    if {[[$inst getMaster] getName] eq $macro} {incr count}
}
if {$count!=$expected} {error "macro count changed"}
puts "ASAP7_SRAM_FLOORPLAN macros=$count die_w=$side die_h=$height"
set_dont_use {*x1p*_ASAP7* *xp*_ASAP7* SDF* ICG*}
set_routing_layers -signal M2-M7 -clock M4-M7
set_global_routing_layer_adjustment M2-M7 0.25
set period_ps 2000.0
set has_sram 1
set native_checkpoint 0
switch -- $::env(STEP) {
    dump {}
    legal - relegal - post_cts {
        if {[llength [$block getBlockages]] || [llength [$block getRegions]]} {error "extra constraints"}
        set f [open /work/place.tsv r]
        set seen {}
        while {[gets $f line] >= 0} {
            lassign [split $line " "] key x y orient typ
            set inst [$block findInst $key]
            if {$inst eq "NULL" || [$inst isFixed] || [[$inst getMaster] getName] ne $typ ||
                [dict exists $seen $key]} {error "stale instance $key"}
            dict set seen $key 1
            $inst setOrient $orient
            $inst setLocation $x $y
            $inst setPlacementStatus PLACED
            if {[$inst getLocation] ne [list $x $y]} {error "placement lost $key"}
        }
        close $f
        if {[dict size $seen]+$expected!=[llength [$block getInsts]]} {error "missing cell"}
        puts "IMEM_PLACED [dict size $seen]"
        write_db $work/$::env(STEP).odb
        write_sdc $work/$::env(STEP).sdc
    }
    repair {
        if {!$parent} {error "post-legalization repair needs the 8-slot geometry"}
        estimate_parasitics -placement
        repair_design -max_wire_length 135 -slew_margin 18 -cap_margin 10
        write_db $work/repair.odb
        write_sdc $work/repair.sdc
    }
    clock {
        if {$parent} {estimate_parasitics -placement}
        clock_tree_synthesis -root_buf BUFx8_ASAP7_75t_R \
            -buf_list {BUFx4_ASAP7_75t_R BUFx8_ASAP7_75t_R} -obstruction_aware \
            -sink_clustering_enable -sink_clustering_size 4 -sink_clustering_max_diameter 65
        repair_clock_nets -max_wire_length 80
        write_db $work/clock.odb
        write_sdc $work/clock.sdc
        puts "CLOCK_INSERTED"

    }
    route {
        set_propagated_clock [all_clocks]
        estimate_parasitics -placement
        report_worst_slack -max -digits 4
        report_worst_slack -min -digits 4
        puts "NATIVE_CHECKPOINT post_cts with hierarchical ties and sparse legalization, no setup or hold repair"
        global_route -guide_file /work/route.guide -congestion_iterations 40 -allow_congestion -verbose
        estimate_parasitics -global_routing
        source /work/metrics.tcl
        error "metrics did not exit"
    }
    default {error "unknown stage"}
}
puts "BLOCKAGES [llength [$block getBlockages]] REGIONS [llength [$block getRegions]]"
if {[llength [$block getBlockages]] || [llength [$block getRegions]]} {error "extra constraints"}
set row [lindex [$block getRows] 0]
puts "ROW [$row getOrigin] [$row getOrient] [[$row getSite] getWidth] [[$row getSite] getHeight] [$row getSiteCount] [$row getSpacing]"
set f [open /work/rows.tsv w]
foreach r [$block getRows] {
    lassign [$r getOrigin] x y
    set site [$r getSite]
    puts $f "$x $y [$r getOrient] [$site getWidth] [$site getHeight] [$r getSiteCount] [$r getSpacing]"
}
close $f
set f [open /work/cells.tsv w]
foreach inst [$block getInsts] {
    set m [$inst getMaster]
    lassign [$inst getLocation] x y
    puts $f "[$inst getName] $x $y [$inst getOrient] [$m getWidth] [$m getHeight] [$inst getPlacementStatus] [$inst isFixed] [$m getName]"
}
close $f
puts "IMEM_DUMP [llength [$block getRows]] [llength [$block getInsts]]"
exit
