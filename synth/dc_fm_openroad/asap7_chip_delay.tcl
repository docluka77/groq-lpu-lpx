# ECO on the validated reset.odb. All min slacks below are in ps.
set block [ord::get_db_block]
set db [ord::get_db]
set dbu [$block getDbUnitsPerMicron]
set rect [$block getCoreArea]
set serial 0
proc branch_buf {net x y drive prefix} {
    global serial block db rect
    if {[info exists ::fantrim] && $prefix eq "drive"} {set prefix spur}
    set tag lpx_${prefix}_[incr serial]
    set master [$db findMaster BUFx${drive}_ASAP7_75t_R]
    if {$master eq "NULL"} {error "Unknown drive $drive"}
    set buf [odb::dbInst_create $block $master ${tag}_src]
    set out [odb::dbNet_create $block $tag]
    if {$buf eq "NULL" || $out eq "NULL"} {error "ECO object collision $tag"}
    set x [expr {max([$rect xMin],min(int($x),[$rect xMax]-[$master getWidth]))}]
    set y [expr {max([$rect yMin],min(int($y),[$rect yMax]-[$master getHeight]))}]
    $buf setLocation $x $y
    $buf setPlacementStatus PLACED
    [$buf findITerm A] connect $net
    [$buf findITerm Y] connect $out
    return $out
}
# Divide the long first-level reset wires into independently driven spans.
set r [$block findInst lpx_rst_buf_1]
lassign [$r getLocation] x y
set source [[$r findITerm Y] getNet]
if {[llength [$source getITerms]] != 5} {error "Unexpected trunk fanout"}
foreach id {2 1367 2732 4097} {
    set dst [$block findInst lpx_rst_buf_$id]
    set pin [$dst findITerm A]
    if {[[$pin getNet] getName] ne "lpx_rst_net_1"} {error "Wrong reset branch"}
    lassign [$dst getLocation] dx dy
    set tap [branch_buf $source $x $y 16f rstspan]
    set tap [branch_buf $tap [expr {($x+$dx)/2}] [expr {($y+$dy)/2}] 24 rstspan]
    $pin disconnect
    $pin connect $tap
}

if {[info exists mx_fix]} {
    source /work/drive.tcl
    source /work/holds.tcl
} else {
set stages {}
set counts {}
foreach {corner margin delay} {tt 65 14.8 ss 95 21.0} {
    set report [open /base/${corner}_min_nonpositive.rpt r]
    set count 0
    while {[gets $report line] >= 0} {
        if {[llength [regexp -all -inline {\S+} $line]] != 5} {continue}
        lassign [regexp -all -inline {\S+} $line] src stype dst dtype slack
        if {![string is double -strict $slack] || $slack > 0} {error "Bad slack $line"}
        if {$stype eq "(input)" && $src ne {kv_in_hi_i[9]}} {
            set key "port:$src"
        } else {
            # This KV bit also launches long paths to other registers.
            if {![regexp {^(_[0-9]+_)/D$} $dst _ inst]} {error "Bad endpoint $dst"}
            set key "pin:$inst"
        }
        set n [expr {int(ceil(($margin-$slack)/$delay))}]
        if {![dict exists $stages $key] || $n > [dict get $stages $key]} {dict set stages $key $n}
        incr count
    }
    close $report
    if {$count != ($corner eq "tt" ? 2907 : 2904)} {error "Unexpected path count $count"}
    puts "HOLD_INPUT $corner $count"
}
# Another input can become the min path after the first path to an
# endpoint is delayed. Cover the remaining live bits in each affected
# interface. Floors are in BUFx2 stages, based on the first route replay.
set floors {
    c2c_deskew_done_i 33 c2c_nack_seq_i 30 c2c_rx_crc8_i 28
    c2c_rx_ts1_seen_i 32 c2c_rx_tx_timestamp_i 29
    csr_paddr_i 29 csr_penable_i 28 csr_psel_i 28
    dot_act_scale_i 19 dot_act_stream_i 27 dot_wt_stream_i 24
    kv_in_hi_i 17 phy_rx_frame_i 24
    spec_logits_i 29 spec_token_ids_i 30 spec_tree_draft_prob_i 32
    spec_tree_parent_i 38 spec_tree_rand_u_i 33
}
foreach p [$block getBTerms] {
    set name [$p getName]
    if {[$p getIoType] ne "INPUT" || ![regexp {^([a-z_0-9]+)(\[[0-9]+\])?$} $name _ field]} {continue}
    if {![dict exists $floors $field] || [dict exists $stages port:$name]} {continue}
    set net [$p getNet]
    if {$net eq "NULL" || ![llength [$net getITerms]]} {continue}
    dict set stages port:$name [dict get $floors $field]
}
# Only the excess over the common KV delay belongs at the D pin.
if {[dict get $stages {port:kv_in_hi_i[9]}] != 17 || [dict get $stages pin:_0744320_] != 23} {
    error "Unexpected KV branch split"
}
dict set stages pin:_0744320_ 6
}
# Estimate occupancy on 10 um tiles from the post-CTS locations. Keep
# chains off crowded tiles and minimize additional Manhattan wirelength.
set tile [expr {10*$dbu}]
set density {}
set added {}
foreach inst [$block getInsts] {
    lassign [$inst getLocation] x y
    set cell [$inst getMaster]
    dict incr density "[expr {$x/$tile}],[expr {$y/$tile}]" [expr {[$cell getWidth]*[$cell getHeight]}]
}
set bm [$db findMaster BUFx2_ASAP7_75t_R]
set ba [expr {[$bm getWidth]*[$bm getHeight]}]
proc choose_tile {x y loads n} {
    global tile rect density added ba dbu
    set xs [list $x]
    set ys [list $y]
    foreach it $loads {
        lassign [[$it getInst] getLocation] lx ly
        lappend xs $lx
        lappend ys $ly
    }
    set xmax [tcl::mathfunc::max {*}$xs]
    set xmin [tcl::mathfunc::min {*}$xs]
    set ymax [tcl::mathfunc::max {*}$ys]
    set ymin [tcl::mathfunc::min {*}$ys]
    set best Inf
    set first_x [expr {([$rect xMin]+$tile-1)/$tile}]
    set first_y [expr {([$rect yMin]+$tile-1)/$tile}]
    set last_x [expr {[$rect xMax]/$tile}]
    set last_y [expr {[$rect yMax]/$tile}]
    for {set i $first_x} {$i < $last_x} {incr i} {
        set px [expr {($i+0.5)*$tile}]
        for {set j $first_y} {$j < $last_y} {incr j} {
            set key "$i,$j"
            set placed [expr {[dict exists $added $key] ? [dict get $added $key] : 0}]
            if {$placed+$n > 94} {continue}
            set used [expr {[dict exists $density $key] ? [dict get $density $key] : 0}]
            set frac [expr {($used+($placed+$n)*$ba)/double($tile*$tile)}]
            if {$frac > 0.78} {continue}
            set py [expr {($j+0.5)*$tile}]
            set detour [expr {max(0,$xmin-$px,$px-$xmax)+max(0,$ymin-$py,$py-$ymax)}]
            set near [expr {abs($px-$x)+abs($py-$y)}]
            set score [expr {($detour+0.18*$near)/$dbu+60*$frac*$frac+0.42*$placed}]
            if {$score < $best} {
                set best $score
                set chosen $key
                set x0 [expr {int($px-1.25*$dbu)}]
                set y0 [expr {int($py-3.6*$dbu+$placed*0.07*$dbu)}]
            }
        }
    }
    if {$best == Inf} {error "No available tiles"}
    dict incr added $chosen $n
    return [list $x0 $y0]
}
set record [open /work/changes.tsv w]
foreach key [lsort [dict keys $stages]] {
    lassign [split $key :] kind name
    set n [dict get $stages $key]
    if {$n < 1 || $n > ([info exists mx_fix] ? 56 : 48)} {error "Check buffer estimate $n"}
    if {$kind eq "port"} {
        if {[string match s_axis_* $name] || [regexp {^(clk|rst_n|scan_mode_i)$} $name]} {error "Excluded input $name"}
        set port [$block findBTerm $name]
        if {$port eq "NULL" || [$port getIoType] ne "INPUT"} {error "Invalid port $name"}
        set net [$port getNet]
        if {[$net getSigType] ne "SIGNAL" || [llength [$net getBTerms]] != 1} {error "Invalid net $name"}
        set loads [$net getITerms]
        set bb [$port getBBox]
        set x [$bb xMin]
        set y [$bb yMin]
        set px $x
        set py $y
        lassign [choose_tile $x $y $loads $n] x y
    } else {
        set inst [$block findInst $name]
        if {![string match DFF* [[$inst getMaster] getName]]} {error "Bad endpoint $name"}
        set pin [$inst findITerm D]
        set net [$pin getNet]
        set loads [list $pin]
        lassign [$inst getLocation] x y
    }
    if {![llength $loads] || [$net getSigType] ne "SIGNAL"} {error "Missing signal $key"}
    puts $record "$key\t[$net getName]\t$n\t[llength $loads]"
    set tap $net
    for {set j 0} {$j < $n} {incr j} {
        set drive 2
        if {$kind eq "port" && $j == $n-1} {set drive 6f}
        set bx [expr {$x+($j%6)*0.45*$dbu}]
        set by [expr {$y+($j/6)*0.35*$dbu}]
        if {[info exists mx_fix] && $kind eq "port" && $j == 0 &&
            abs($px-$x)+abs($py-$y) > 65*$dbu} {
            set bx $px
            set by $py
            set drive 8
        }
        set tap [branch_buf $tap $bx $by $drive hold]
    }
    foreach it $loads {
        if {[$it getIoType] ne "INPUT"} {error "Unexpected internal driver $key"}
        $it disconnect
        $it connect $tap
    }
    dict incr counts $kind
}
close $record
puts "HOLD_TILES n=[dict size $added] max=[tcl::mathfunc::max {*}[dict values $added]]"
puts "HOLD_ECO $counts new_buffers=$serial"
global_connect
detailed_placement
check_placement
write_db /work/delay.odb
write_sdc /work/delay.sdc
