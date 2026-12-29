set work /work
set pdk /asap7
set top groq_native_rows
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
}
read_db /base/global.odb
source $pdk/setRC.tcl
read_sdc /base/global.sdc
set block [ord::get_db_block]
if {[$block getName] ne $top} {error "wrong top"}
set dbu [$block getDbUnitsPerMicron]
set area [$block getDieArea]
set side [expr {double([$area dx])/$dbu}]
set db [ord::get_db]
set_routing_layers -signal M2-M7 -clock M4-M7
set_global_routing_layer_adjustment M2-M7 0.25
proc drive {source label strength} {
    global block db
    set terms {}
    set x 0
    set y 0
    foreach pin [$source getITerms] {
        if {[[$pin getMTerm] getIoType] eq "OUTPUT"} {continue}
        lassign [$pin getAvgXY] ok px py
        if {!$ok} {error "unplaced pin"}
        lappend terms $pin
        incr x $px
        incr y $py
    }
    set n [llength $terms]
    if {$n<16} {error "unexpected loads on $label"}
    set master [$db findMaster ${strength}_ASAP7_75t_R]
    if {$master eq "NULL"} {error "missing buffer $strength"}
    set inst [odb::dbInst_create $block $master $label]
    set branch [odb::dbNet_create $block ${label}_o]
    $inst setLocation [expr {$x/$n}] [expr {$y/$n}]
    $inst setPlacementStatus PLACED
    [$inst findITerm A] connect $source
    [$inst findITerm Y] connect $branch
    foreach pin $terms {
        $pin disconnect
        $pin connect $branch
    }
    return $n
}
set origins {}
foreach inst [$block getInsts] {
    if {[[$inst getMaster] getName] ne "AND3x4_ASAP7_75t_R"} {continue}
    set net [[$inst findITerm Y] getNet]
    if {[llength [$net getITerms]]==65} {lappend origins $net}
}
if {[llength $origins]!=81} {error "wrong write enable population"}
set n 0
foreach net $origins {
    if {[drive $net we_driver_[incr n] BUFx16f]!=64} {error "not 64 loads"}
}
foreach term [$block getBTerms] {
    set key [string map [list "\\" ""] [$term getName]]
    if {[info exists input_net($key)]} {error "ambiguous name $key"}
    set input_net($key) [$term getNet]
}
foreach port {data_i[195] data_i[196] data_i[202] mask_i[7]} {
    set net $input_net($port)
    drive $net in_driver_[incr n] BUFx12
}
# Shorten only a non-inverting section and verify the exact old chain.
foreach path {
    {load_slew1736 load_slew1704 load_slew1699 wire1691 load_slew1690}
    {load_slew1736 load_slew1717 load_slew1715 load_slew1714 load_slew1713}
} {
    set net [$block findNet _08198_]
    foreach buf $path {
        set inst [$block findInst $buf]
        set pin [$inst findITerm A]
        if {![string match BUFx* [[$inst getMaster] getName]] || [[$pin getNet] getName] ne [$net getName]} {
            error "unexpected read tree $buf"
        }
        set net [[$inst findITerm Y] getNet]
    }
    $pin disconnect
    $pin connect [$block findNet _08198_]
}
puts "ROWS_NEW_DRIVERS $n"
detailed_placement
check_placement
set_propagated_clock [all_clocks]
global_route -guide_file $work/route.guide -congestion_iterations 40 -allow_congestion -verbose
estimate_parasitics -global_routing
source /work/metrics.tcl
