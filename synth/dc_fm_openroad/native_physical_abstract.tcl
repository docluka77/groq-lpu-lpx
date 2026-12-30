# Export real macro geometry. No parent timing model is produced.
set_thread_count 1
read_db /base/$::env(DB).odb
set block [ord::get_db_block]
set top [$block getName]
if {$top ne $::env(TOP)} {error "wrong design $top"}
if {$top eq "groq_native_lpu"} {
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
    write_db /work/pins.odb
}
set n 0
foreach term [$block getBTerms] {
    if {[$term getSigType] in {POWER GROUND}} {continue}
    if {[llength [$term getBPins]]==0} {error "unplaced pin [$term getName]"}
    incr n
}
write_abstract_lef /work/block.lef
puts "NATIVE_ABSTRACT_DONE $top pins=$n"
exit
