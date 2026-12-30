# Complete cluster geometry only. No placeholder timing arcs.
set_thread_count 2
set pdk /asap7
define_corners tt ss
read_lef $pdk/lef/asap7_tech_1x_201209.lef
read_lef $pdk/lef/asap7sc7p5t_28_R_1x_220121a.lef
foreach file [lsort [glob /work/lef/*.lef]] {read_lef $file}
foreach c {tt ss} {
    foreach family {AO INVBUF OA SEQ SIMPLE} {
        set libs [glob $pdk/lib_unpacked/asap7sc7p5t_${family}_RVT_[string toupper $c]_nldm_*.lib]
        if {[llength $libs]!=1} {error "library ambiguity"}
        read_liberty -corner $c [lindex $libs 0]
    }
}
read_verilog /work/parent.v
link_design groq_native_cluster
set block [ord::get_db_block]
set n [llength [$block getInsts]]
set np [llength [$block getBTerms]]
puts "CLUSTER_LINK instances=$n pins=$np"
if {$n!=2287409 || $np==0} {error "unexpected cut inventory"}
foreach p [$block getBTerms] {
    if {[$p getNet] eq "NULL"} {error "detached top port [$p getName]"}
}
source /repo/synth/dc_fm_openroad/asap7_literal_ties.tcl
materialize_asap7_ties 0
initialize_floorplan -site asap7sc7p5t -die_area {0 0 4320 3726} -core_area {5.4 5.4 4314.6 3720.6}
source $pdk/openRoad/make_tracks.tcl
set dbu [$block getDbUnitsPerMicron]
set core [$block getCoreArea]
set pcount 0
set boxes {}
set counts {}
set openouts 0
set signals 0
foreach inst [$block getInsts] {
    set key [[$inst getMaster] getName]
    if {![string match groq_native_* $key]} {continue}
    set i 0
    if {[dict exists $counts $key]} {set i [dict get $counts $key]}
    dict incr counts $key
    switch -glob -- $key {
        groq_native_lpu_* {
            set j [string index $key end]
            set x [expr {$j<4 ? 54.0 : 3402.0}]
            set y [expr {54.0+918*($j%4)}]
            set exp 3419
        }
        groq_native_rows {
            set x [expr {1107+216*($i%10)}]
            set y [expr {980.1+153.9*($i/10)}]
            set exp 1049
        }
        groq_native_imem {set x 1215; set y 1782; set exp 1361}
        groq_native_params {set x 950.4; set y 81; set exp 1876}
        groq_native_kv {set x 1549.8; set y 81; set exp 1039}
        groq_native_kernel {
            set x [expr {2095.2+410.4*($i%3)}]
            set y [expr {40.5+297*($i/3)}]
            set exp 302
        }
        default {error "unknown physical master $key"}
    }
    set sig 0
    set no 0
    foreach pin [$inst getITerms] {
        set t [$pin getMTerm]
        if {[$t getSigType] in {POWER GROUND}} {continue}
        incr sig
        if {[$pin getNet] eq "NULL"} {
            if {[$t getIoType] ne "OUTPUT"} {error "open input [$inst getName]/[$t getName]"}
            incr no
        }
    }
    if {$sig!=$exp} {error "signal count $key $sig != $exp"}
    incr openouts $no
    incr signals $sig
    $inst setOrient R0
    $inst setLocation [expr {round($x*$dbu)}] [expr {round($y*$dbu)}]
    $inst setPlacementStatus LOCKED
    if {![$inst isFixed]} {error "unfixed [$inst getName]"}
    set box [$inst getBBox]
    set a [$box xMin]
    set b [$box yMin]
    set c [$box xMax]
    set d [$box yMax]
    if {$a<[$core xMin] || $b<[$core yMin] || $c>[$core xMax] || $d>[$core yMax]} {error "outside core $key"}
    foreach other $boxes {
        lassign $other x0 y0 x1 y1 prev
        if {$a<$x1 && $x0<$c && $b<$y1 && $y0<$d} {error "overlap $prev $key"}
    }
    lappend boxes [list $a $b $c $d $key]
    incr pcount
    puts "CLUSTER_BLOCK $key $a $b $c $d $sig $no [$inst getName]"
}
if {$pcount!=69 || [dict size $counts]!=13 || [dict get $counts groq_native_rows]!=50 || [dict get $counts groq_native_kernel]!=8} {error "missing physical blocks"}
puts "CLUSTER_FIXED count=$pcount signals=$signals open_outputs=$openouts dbu=$dbu"
report_design_area
write_db /work/cluster.odb
write_verilog /work/cluster.v
puts "CLUSTER_FLOORPLAN_DONE"
exit
