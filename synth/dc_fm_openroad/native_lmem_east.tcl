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
set agupin [[$block findInst u_rd_agu/_1544_] findITerm CLK]
if {[[$agupin getNet] getName] ne "group_ecc_80_out"} {error "AGU launch changed"}
$agupin disconnect
$agupin connect [$block findNet agu_clk_out]
foreach inst [$block getInsts] {
    set key [string map [list "\\" ""] [$inst getName]]
    if {[info exists instance($key)]} {error "ambiguous name $key"}
    set instance($key) $inst
}
foreach {key old target} {
    drv_local_sel_0_6 group_ecc_2_out trunk_1_2_out
    u_rd_agu/_1547_ group_ecc_80_out agu_clk_out
    gen_banks[0].gen_sub_macro[1].u_sram_macro/drv_local_sram_0_3 group_ecc_38_out trunk_0_2_out
} {
    set pin [$instance($key) findITerm CLK]
    set source [$block findNet $target]
    if {[[$pin getNet] getName] ne $old || [$source getSigType] ne "CLOCK"} {error "bad launch $key"}
    $pin disconnect
    $pin connect $source
    puts "LAUNCH $key $old $target"
}
set trimmed 0
for {set i 64} {$i<96} {incr i} {
    set name [format {stream_out_data[%d]} $i]
    set term [$block findBTerm $name]
    if {$term eq "NULL" || [$term getIoType] ne "OUTPUT"} {error "wrong port $name"}
    set original [$term getNet]
    set net $original
    set chain {}
    while {[llength [$net getITerms]]+[llength [$net getBTerms]]==2} {
        set drv {}
        foreach it [$net getITerms] {
            if {[$it getIoType] eq "OUTPUT"} {lappend drv $it}
        }
        if {[llength $drv]!=1} {error "undriven $name"}
        set cell [[lindex $drv 0] getInst]
        if {![string match BUFx*_ASAP7_75t_R [[$cell getMaster] getName]]} {break}
        lappend chain $cell
        set net [[$cell findITerm A] getNet]
    }
    set count [llength $chain]
    if {$count>1} {
        set keep [lindex $chain end]
        set out [$keep findITerm Y]
        set oldnets {}
        foreach cell [lrange $chain 0 end-1] {
            lappend oldnets [[$cell findITerm A] getNet]
        }
        $out disconnect
        foreach cell [lrange $chain 0 end-1] {odb::dbInst_destroy $cell}
        foreach old $oldnets {
            if {[llength [$old getITerms]] || [llength [$old getBTerms]]} {error "live branch"}
            odb::dbNet_destroy $old
            incr trimmed
        }
        $out connect $original
    }
    set y [expr {211.980+($i-64)*0.096}]
    place_pin -pin_name $name -layer M4 -location [list 243.0 $y] -pin_size {0.084 0.024} -force_to_die_boundary -placed_status
    puts "READ_PORT $name $count $y"
}
puts "READ_BUFFERS_REMOVED $trimmed"
set ports [open /work/ports.txt w]
foreach term [$block getBTerms] {
    if {[$term getSigType] ne "SIGNAL"} {continue}
    if {[llength [$term getBPins]]!=1} {error "ambiguous pin"}
    set pin [lindex [$term getBPins] 0]
    foreach box [$pin getBoxes] {
        puts $ports "[$term getName] [[$box getTechLayer] getName] [$box xMin] [$box yMin] [$box xMax] [$box yMax] [$pin getPlacementStatus]"
    }
}
close $ports
# Minimize the return trip of the high half's double-error flag.
foreach {key type x y} {_5114_ OA21x2 171000 201000 wire4134 BUFx12f 215000 199000} {
    set inst [$block findInst $key]
    if {[[$inst getMaster] getName] ne "${type}_ASAP7_75t_R"} {error "unexpected gate $key"}
    $inst setLocation $x $y
    $inst setPlacementStatus PLACED
}
detailed_placement
check_placement
set_propagated_clock [all_clocks]
puts "NATIVE_CHECKPOINT LPU MEM east read port reroute"
global_route -guide_file $work/route.guide -congestion_iterations 40 -allow_congestion -verbose
estimate_parasitics -global_routing
report_checks -corner ss -path_delay max -sort_by_slack -group_count 256 -endpoint_count 3 -format summary -digits 4 > /work/tail.rpt
source /work/metrics.tcl
