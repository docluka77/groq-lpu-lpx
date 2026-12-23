# Target nets reaching the guard band after routed RC estimation. Source
# this after branch_buf is defined. Use physical pins, not net-name guesses.
proc drive_groups {points} {
    global dbu
    set xs [lsort -integer -index 0 $points]
    set ys [lsort -integer -index 1 $points]
    set w [expr {[lindex $xs end 0]-[lindex $xs 0 0]}]
    set h [expr {[lindex $ys end 1]-[lindex $ys 0 1]}]
    set count [llength $points]
    if {$count <= 16 && ($w+$h) <= 110*$dbu} {return [list $points]}
    set mid [expr {$count/2}]
    if {$h > $w} {set xs $ys}
    return [concat [drive_groups [lrange $xs 0 $mid-1]] [drive_groups [lrange $xs $mid end]]]
}

proc drive_output {net src x y} {
    global serial block db rect
    # Keep the original port net. Redirect only its existing internal driver.
    set tag lpx_pad_[incr serial]
    set master [$db findMaster BUFx12_ASAP7_75t_R]
    if {$master eq "NULL"} {error "Unknown pad buffer"}
    set buf [odb::dbInst_create $block $master ${tag}_src]
    set in [odb::dbNet_create $block $tag]
    if {$buf eq "NULL" || $in eq "NULL"} {error "Pad name collision"}
    $buf setLocation [expr {min($x,[$rect xMax]-[$master getWidth])}] $y
    $buf setPlacementStatus PLACED
    $src disconnect
    $src connect $in
    [$buf findITerm A] connect $in
    [$buf findITerm Y] connect $net
}

proc drive_net {net} {
    global dbu
    if {[$net getSigType] ne "SIGNAL" || [$net isSpecial]} {
        puts "DRIVE_SKIPPED non-data [$net getName]"
        return
    }
    set ports [$net getBTerms]
    set drivers {}
    set points {}
    foreach it [$net getITerms] {
        set inst [$it getInst]
        if {[$it getIoType] eq "OUTPUT"} {
            lappend drivers $it
        } elseif {[$it getIoType] eq "INPUT"} {
            lassign [$inst getLocation] ax ay
            lappend points [list $ax $ay $it]
        } else {
            error "Invalid data pin on [$net getName]"
        }
    }
    if {[llength $ports]} {
        if {[llength $ports] != 1} {error "Aliased port [$net getName]"}
        set port [lindex $ports 0]
        if {[$port getIoType] eq "INPUT"} {
            # The first delay cell will be placed at the boundary.
            puts "DRIVE_INPUT [$port getName]"
            return
        }
        if {[$port getIoType] ne "OUTPUT"} {error "Unexpected port [$net getName]"}
    }
    if {[llength $drivers] != 1} {error "Driver count on [$net getName]"}
    set pin [lindex $drivers 0]
    set driver [$pin getInst]
    lassign [$driver getLocation] x y
    if {[llength $ports]} {
        drive_output $net $pin $x $y
        return
    }
    if {![llength $points]} {error "No sinks on [$net getName]"}
    set groups [drive_groups $points]
    set base $net
    if {[llength $groups] > 1 && ![regexp {^(BUFx24|CKINVDCx20)_} [[$driver getMaster] getName]]} {
        set base [branch_buf $net $x $y 12 drive]
    }
    # Each group owns its own span. Put the first stage at the original
    # source so the weak driver never sees the long wire capacitance.
    foreach group $groups {
        set mx 0
        set my 0
        foreach point $group {
            incr mx [lindex $point 0]
            incr my [lindex $point 1]
        }
        set dx [expr {$mx/[llength $group]-$x}]
        set dy [expr {$my/[llength $group]-$y}]
        set spans [expr {max(1,int(ceil((abs($dx)+abs($dy))/(105.0*$dbu))))}]
        set n $base
        for {set i 0} {$i < $spans} {incr i} {
            set n [branch_buf $n [expr {$x+$i*$dx/$spans}] [expr {$y+$i*$dy/$spans}] 12 drive]
        }
        if {[llength $group] > 1 && abs($dx)+abs($dy) > 40*$dbu} {
            set n [branch_buf $n [expr {$x+$dx}] [expr {$y+$dy}] 12 drive]
        }
        foreach point $group {
            set it [lindex $point 2]
            $it disconnect
            $it connect $n
        }
    }
}
set targets {}
foreach report {/base/limits.rpt /base/transition_watch.rpt} {
    set fp [open $report r]
    while {[gets $fp line] >= 0} {
        if {![string match "*(VIOLATED)*" $line]} {continue}
        if {[info exists trim_guard] && $report eq "/base/transition_watch.rpt"} {
            set tokens [regexp -all -inline {\S+} $line]
            if {[llength $tokens]!=5 || ![string is double -strict [lindex $tokens 2]]} {
                error "Invalid slew diagnostic $line"
            }
            if {[lindex $tokens 2]<$trim_guard} {continue}
        }
        if {[regexp {^\s*([^ /]+)/([^ ]+)\s+} $line match inst pin]} {
            set obj [$block findInst $inst]
            if {$obj eq "NULL"} {error "Invalid limit instance $inst"}
            set it [$obj findITerm $pin]
            if {$it eq "NULL"} {error "Invalid limit terminal $inst/$pin"}
            set net [$it getNet]
        } elseif {[regexp {^\s*([^ /]+)\s+} $line match port]} {
            set term [$block findBTerm $port]
            if {$term eq "NULL"} {error "Invalid limit port $port"}
            set net [$term getNet]
        } else {
            error "Unparsed limit $line"
        }
        if {$net eq "NULL"} {error "Unconnected pin in $line"}
        set name [$net getName]
        # Do not cascade new output drivers on existing pad buffers.
        if {[info exists trim_guard] && $report eq "/base/transition_watch.rpt" &&
            ([llength [$net getBTerms]] || [string match lpx_pad_* $name])} {continue}
        # The first trunk is separately split into eight reset spans.
        if {[string match lpx_rst_* $name] || $name eq "core_rst_n"} {continue}
        dict set targets $name $net
    }
    close $fp
}
set drive_first $serial
set record [open /work/drive.tsv w]
foreach name [lsort [dict keys $targets]] {
    set n [dict get $targets $name]
    set count [llength [$n getITerms]]
    set start $serial
    drive_net $n
    puts $record "$name\t$count\t[expr {$serial-$start}]"
}
close $record
puts "DRIVE_ECO nets=[dict size $targets] inserted=[expr {$serial-$drive_first}]"
