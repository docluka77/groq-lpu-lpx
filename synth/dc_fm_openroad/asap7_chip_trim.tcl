# Incremental ECO on delay.odb. Keep the routed input chains intact.
# Recheck both corners after detailed placement and a new global route.
set prev $serial
set trim_guard 275.0
source /work/drive.tcl
set pins {}
foreach {corner reserve delay} {tt 36.0 14.8 ss 52.0 21.0} {
    set fp [open /base/${corner}_min_nonpositive.rpt r]
    while {[gets $fp line] >= 0} {
        set fields [regexp -all -inline {\S+} $line]
        if {[llength $fields]<2 || [lindex $fields 0] eq "Startpoint" ||
            [string trim $line] eq "No paths found."} {continue}
        lassign $fields src stype dst dtype slack
        if {[llength $fields]!=5 || ![string is double -strict $slack] ||
            $slack>0 || ![regexp {^(_[0-9]+_)/D$} $dst _ name]} {
            error "Unexpected residual min path $line"
        }
        set n [expr {int(ceil(($reserve-$slack)/$delay))}]
        if {$n<1 || $n>8} {error "Trim range exceeded for $dst"}
        if {![dict exists $pins $name] || [dict get $pins $name]<$n} {dict set pins $name $n}
    }
    close $fp
}
dict for {name n} $pins {
    set obj [$block findInst $name]
    if {$obj eq "NULL" || ![string match DFF* [[$obj getMaster] getName]]} {error "Bad trim target $name"}
    set pin [$obj findITerm D]
    set net [$pin getNet]
    if {$net eq "NULL" || [$net getSigType] ne "SIGNAL"} {error "Invalid trim net"}
    lassign [$obj getLocation] x y
    puts "TRIM_PIN $name/D stages=$n"
    for {set i 0} {$i<$n} {incr i} {
        set net [branch_buf $net [expr {$x-($n-$i)*0.45*$dbu}] $y 2 trim]
    }
    $pin disconnect
    $pin connect $net
}
if {$serial <= $prev} {error "No changes requested"}
puts "HOLD_ECO prior=$prev pins=[dict size $pins] new_buffers=$serial"
global_connect
detailed_placement
check_placement
write_db /work/delay.odb
write_sdc /work/delay.sdc
