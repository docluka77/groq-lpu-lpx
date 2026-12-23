# From the structurally checked delay.odb, reshape only the explicitly
# enumerated address and activation cones. All units below use µm in dbu.
set total_sinks 0
set total_orig 0
set total_roots 0

proc fanout_halves {points} {
    set x [lsort -integer -index 0 $points]
    set y [lsort -integer -index 1 $points]
    if {[lindex $y end 1]-[lindex $y 0 1] > [lindex $x end 0]-[lindex $x 0 0]} {set x $y}
    set mid [expr {[llength $x]/2}]
    return [list [lrange $x 0 $mid-1] [lrange $x $mid end]]
}

proc fanout_center {points} {
    set x 0
    set y 0
    foreach p $points {
        incr x [lindex $p 0]
        incr y [lindex $p 1]
    }
    return [list [expr {$x/[llength $points]}] [expr {$y/[llength $points]}]]
}

# A wide activation bus can reach many separated multiplier rows.
# Limit both endpoint fanout and Manhattan span of each leaf.
proc fanout_leaves {points} {
    global dbu
    if {[llength $points] <= 26} {
        set xs [lsort -integer -index 0 $points]
        set ys [lsort -integer -index 1 $points]
        if {[lindex $xs end 0]-[lindex $xs 0 0]+[lindex $ys end 1]-[lindex $ys 0 1] <= 104*$dbu} {
            return [list [list {*}[fanout_center $points] $points]]
        }
    }
    lassign [fanout_halves $points] lo hi
    return [concat [fanout_leaves $lo] [fanout_leaves $hi]]
}

proc fanout_local {net group} {
    foreach pt [lindex $group 2] {
        set pin [lindex $pt 2]
        $pin disconnect
        $pin connect $net
    }
}

# Up to four separately driven trunks leave a source. Each trunk serves
# one spatial quadrant. Subdivide before driving long parallel segments.
proc fanout_drive {net x y groups root} {
    global dbu
    set n [llength $groups]
    set distance 0
    foreach g $groups {
        incr distance [expr {abs($x-[lindex $g 0])+abs($y-[lindex $g 1])}]
    }
    if {!$root && $n==1 && $distance<=24*$dbu} {
        fanout_local $net [lindex $groups 0]
        return
    }
    if {!$root && $n<=6 && $distance<=165*$dbu} {
        foreach g $groups {
            set branch [branch_buf $net [lindex $g 0] [lindex $g 1] 12 fan]
            fanout_local $branch $g
        }
        return
    }
    if {$n==1} {
        set partitions [list $groups]
    } elseif {$n<=3} {
        set partitions {}
        foreach g $groups {lappend partitions [list $g]}
    } else {
        set partitions {}
        foreach half [fanout_halves $groups] {
            lappend partitions {*}[fanout_halves $half]
        }
    }
    foreach part $partitions {
        lassign [fanout_center $part] u v
        set dx [expr {$u-$x}]
        set dy [expr {$v-$y}]
        set d [expr {abs($dx)+abs($dy)}]
        set branch $net
        if {$d>38*$dbu} {
            set hops [expr {int(ceil($d/(115.0*$dbu)))}]
            for {set k 0} {$k<$hops} {incr k} {
                set branch [branch_buf $branch [expr {$x+$dx*$k/$hops}] [expr {$y+$dy*$k/$hops}] 16f fan]
            }
        }
        set branch [branch_buf $branch $u $v [expr {[llength $part]==1 ? 12 : 24}] fan]
        fanout_drive $branch $u $v $part 0
    }
}

proc fanout_tree {id driver pin retained remove direct inverse} {
    global block db total_sinks total_orig total_roots serial
    set inst [$block findInst $driver]
    set origin [[$inst findITerm $pin] getNet]
    if {[$origin getSigType] ne "SIGNAL"} {error "Unexpected source $driver"}
    lassign [$inst getLocation] x y
    set nets [dict create [$origin getName] 1]
    set old {}
    set discard {}
    set pc_net NULL
    foreach name $remove {
        set gate [$block findInst $name]
        if {$gate eq "NULL" || ![regexp {^(BUF|CKINVDC|INV)x} [[$gate getMaster] getName]]} {
            error "Unknown tree gate $name"
        }
        lappend old $gate
        set n [[$gate findITerm Y] getNet]
        if {[llength [$n getBTerms]] || [$n getSigType] ne "SIGNAL" || [dict exists $nets [$n getName]]} {
            error "Bad branch $name"
        }
        dict set nets [$n getName] 1
        if {$name eq $retained} {set pc_net $n} else {lappend discard $n}
    }

    foreach {pol taps} [list 0 $direct 1 $inverse] {
        if {![llength $taps]} {continue}
        set points {}
        foreach {name term} $taps {
            set obj [$block findInst $name]
            set it [$obj findITerm $term]
            if {[$it getIoType] ne "INPUT" || ![dict exists $nets [[$it getNet] getName]]} {
                error "Unexpected load $name/$term"
            }
            lassign [$obj getLocation] u v
            lappend points [list $u $v $it]
        }
        if {$pol} {
            if {$pc_net eq "NULL"} {error "Missing PC polarity"}
            set top $pc_net
            set inv [odb::dbInst_create $block [$db findMaster INVx4_ASAP7_75t_R] lpx_pc_inv_$id]
            $inv setLocation $x $y
            $inv setPlacementStatus PLACED
            [$inv findITerm A] connect $origin
            [[$block findInst $retained] findITerm Y] disconnect
            [$inv findITerm Y] connect $top
            incr serial
        } else {
            set top [branch_buf $origin $x $y 8 fan]
        }
        fanout_drive $top $x $y [fanout_leaves $points] 1
        incr total_sinks [llength $points]
    }
    foreach gate $old {odb::dbInst_destroy $gate}
    foreach n $discard {
        if {[llength [$n getITerms]] || [llength [$n getBTerms]]} {error "In-use branch [$n getName]"}
        odb::dbNet_destroy $n
    }
    incr total_roots
    incr total_orig [llength $old]
}
source /work/fanouts.tcl
puts "FANOUT_DONE roots=$total_roots sinks=$total_sinks old=$total_orig new=$serial"
if {$total_roots!=280 || $total_sinks<50000} {error "Wrong LPX configuration"}
global_connect
detailed_placement
check_placement
write_db /work/fanout.odb
write_sdc /work/fanout.sdc
write_verilog /work/fanout_pre.v
