# Multiple short paths can share the same physical input. Include alternate
# launches, then delay each affected input once, before the old chain.
set pins {}
set ports {}
foreach {corner guard delay} {tt 65 14.8 ss 95 21.0} {
    foreach group {min_nonpositive min_alternates} {
        set fp [open /base/${corner}_${group}.rpt r]
        while {[gets $fp line] >= 0} {
            set fields [regexp -all -inline {\S+} $line]
            if {[llength $fields]<2 || [lindex $fields 0] eq "Startpoint" ||
                [string trim $line] eq "No paths found."} {continue}
            lassign $fields src class dst type slack
            if {[llength $fields]!=5 || ![string is double -strict $slack]} {error "Bad path $line"}
            if {$class eq "(input)"} {
                if {$slack > 5.0} {continue}
                if {![regexp {^(phy_rx_frame_i|dot_(act|wt)_stream_i)\[[0-9]+\]$} $src]} {
                    error "Unexpected launch $line"
                }
                set n [expr {int(ceil(($guard-$slack)/$delay))}]
                if {$n < 1 || $n > 40} {error "Unreviewed delay $src $n"}
                if {![dict exists $ports $src] || $n>[dict get $ports $src]} {dict set ports $src $n}
            } else {
                if {$slack>3.0} {continue}
                if {![regexp {^(_[0-9]+_)/D$} $dst _ name]} {error "Bad trim pin $line"}
                set n [expr {int(ceil((($corner eq "tt" ? 36.0 : 52.0)-$slack)/$delay))}]
                if {$n < 1 || $n > 8} {error "Unexpected pin margin $dst"}
                if {![dict exists $pins $name] || $n>[dict get $pins $name]} {dict set pins $name $n}
            }
        }
        close $fp
    }
}
dict for {name n} $ports {
    set port [$block findBTerm $name]
    if {$port eq "NULL" || [$port getIoType] ne "INPUT"} {error "Invalid port $name"}
    set net [$port getNet]
    set loads [$net getITerms]
    if {[$net getSigType] ne "SIGNAL" || [llength [$net getBTerms]] != 1 ||
        [llength $loads] != 1} {error "Expected single input chain $name"}
    set it [lindex $loads 0]
    set buf [$it getInst]
    if {[$it getIoType] ne "INPUT" || ![string match BUFx* [[$buf getMaster] getName]]} {
        error "Unexpected port sink $name"
    }
    lassign [$buf getLocation] x y
    puts "TRIM_PORT $name stages=$n"
    for {set i 0} {$i<$n} {incr i} {
        set net [branch_buf $net [expr {$x+($i%5)*0.45*$dbu}] [expr {$y+($i/5)*0.35*$dbu}] 2 trim]
    }
    $it disconnect
    $it connect $net
}
