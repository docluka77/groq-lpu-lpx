# Native LPU import with two real memory abstracts and both mapped MXMs.
set_thread_count 2
set pdk /asap7
define_corners tt ss
read_lef $pdk/lef/asap7_tech_1x_201209.lef
read_lef $pdk/lef/asap7sc7p5t_28_R_1x_220121a.lef
read_lef /mem/groq_native_lmem.lef
foreach c {tt ss} {
    foreach family {AO INVBUF OA SEQ SIMPLE} {
        set libs [glob $pdk/lib_unpacked/asap7sc7p5t_${family}_RVT_[string toupper $c]_nldm_*.lib]
        if {[llength $libs]!=1} {error "library ambiguity"}
        read_liberty -corner $c [lindex $libs 0]
    }
    read_liberty -corner $c /mem/groq_native_lmem_$c.lib
}
read_verilog /work/lpu.v
link_design groq_native_lpu
set block [ord::get_db_block]
set n [llength [$block getInsts]]
set np [llength [$block getBTerms]]
puts "LPU_LINK instances=$n pins=$np"
if {$np!=3419 || $n!=$::env(OR_CELLS)+2} {error "wrong inventory"}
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
foreach {inst x orient} {u_mem_w 21.6 R0 u_mem_e 599.4 MY} {
    set m [$block findInst $inst]
    if {$m eq "NULL" || [[$m getMaster] getName] ne "groq_native_lmem"} {error "no memory $inst"}
    set sig 0
    foreach p [$m getITerms] {
        if {[[$p getMTerm] getSigType] in {POWER GROUND}} {continue}
        if {[$p getNet] eq "NULL"} {error "disconnected $inst/[[$p getMTerm] getName]"}
        incr sig
    }
    if {$sig!=746} {error "wrong pin count"}
    place_macro -macro_name $inst -location [list $x 237.06] -orientation $orient
    if {![$m isFixed]} {error "unfixed memory"}
    puts "LPU_MEMORY $inst pins=$sig at=[$m getLocation] orientation=[$m getOrient]"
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
puts "LPU_FLOORPLAN_DONE"
exit
