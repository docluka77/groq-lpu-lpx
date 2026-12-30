# Initial native LPU with both real memory and arithmetic views.
set_thread_count 2
set pdk /asap7
define_corners tt ss
read_lef $pdk/lef/asap7_tech_1x_201209.lef
read_lef $pdk/lef/asap7sc7p5t_28_R_1x_220121a.lef
read_lef /mem/groq_native_lmem.lef
read_lef /mxm/mxm.lef
foreach c {tt ss} {
    foreach family {AO INVBUF OA SEQ SIMPLE} {
        set libs [glob $pdk/lib_unpacked/asap7sc7p5t_${family}_RVT_[string toupper $c]_nldm_*.lib]
        if {[llength $libs]!=1} {error "library ambiguity"}
        read_liberty -corner $c [lindex $libs 0]
    }
    read_liberty -corner $c /mem/groq_native_lmem_$c.lib
    read_liberty -corner $c /mxm/mxm_$c.lib
}
read_verilog /work/lpu.v
link_design groq_native_lpu
set block [ord::get_db_block]
set n [llength [$block getInsts]]
set np [llength [$block getBTerms]]
puts "LPU_LINK instances=$n pins=$np"
if {$np!=3419 || $n!=422454+4} {error "wrong inventory"}
set lost {}
foreach p [$block getBTerms] {
    if {[$p getNet] eq "NULL"} {lappend lost [$p getName]}
}
if {[llength $lost]} {error "detached top terminals [lrange $lost 0 8]"}
source /repo/synth/dc_fm_openroad/asap7_literal_ties.tcl
materialize_asap7_ties 0
set count [llength [$block getInsts]]
puts "LPU_TIES [expr {$count-$n}]"
initialize_floorplan -site asap7sc7p5t -die_area {0 0 864 864} -core_area {5.4 5.4 858.6 858.6}
source $pdk/openRoad/make_tracks.tcl
source $pdk/setRC.tcl
# Separate rows with a central channel. Use exact DBU coordinates to
# keep each large block inside the original 864 um LPU perimeter.
foreach {inst type x y orient count} {
    u_mem_w groq_native_lmem 32400 27000 R0 746
    u_mxm_e groq_native_mxm 461700 36720 R0 1583
    u_mxm_w groq_native_mxm 32400 457380 R0 1583
    u_mem_e groq_native_lmem 589680 447120 MY 746
} {
    set m [$block findInst $inst]
    if {$m eq "NULL" || [[$m getMaster] getName] ne $type} {error "wrong block $inst"}
    set sig 0
    foreach pin [$m getITerms] {
        if {[[$pin getMTerm] getSigType] in {POWER GROUND}} {continue}
        if {[$pin getNet] eq "NULL"} {error "open pin $inst/[[$pin getMTerm] getName]"}
        incr sig
    }
    if {$sig!=$count} {error "wrong terminal count $inst"}
    $m setOrient $orient
    $m setLocation $x $y
    $m setPlacementStatus LOCKED
    if {![$m isFixed]} {error "unfixed $inst"}
    set box [$m getBBox]
    puts "LPU_HARD $inst $type $sig [$box xMin] [$box yMin] [$box xMax] [$box yMax] [$m getOrient]"
}
set names {}
foreach term [$block getBTerms] {lappend names [$term getName]}
if {[llength [lsort -unique $names]]!=3419} {error "pin set"}
set i 0
foreach name [lsort -dictionary $names] {
    set x [expr {$i<1710 ? 0.0 : 864.0}]
    set y [expr {21.612+($i%1710)*0.480}]
    place_pin -pin_name $name -layer M4 -location [list $x $y] -pin_size {0.084 0.024} -force_to_die_boundary -placed_status
    incr i
}
create_clock -name core -period 2000 [get_ports clk]
set inputs {}
foreach p [all_inputs] {
    if {[get_full_name $p] ni {clk rst_n}} {lappend inputs $p}
}
if {[llength $inputs]!=1753 || [llength [all_outputs]]!=1664} {error "IO count"}
set_input_delay -clock core 200 $inputs
set_output_delay -clock core 200 [all_outputs]
set_driving_cell -lib_cell BUFx2_ASAP7_75t_R $inputs
set_load 5.0 [all_outputs]
set_false_path -from [get_ports rst_n]
set_case_analysis 1 [get_ports rst_n]
report_design_area
write_db /work/floorplan.odb
write_sdc /work/floorplan.sdc
write_verilog /work/floorplan.v
write_abstract_lef /work/block.lef
puts "LPU_CUT_DONE"
exit
