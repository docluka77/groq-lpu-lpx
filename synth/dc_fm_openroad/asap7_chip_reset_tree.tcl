# Rebuild only the non-inverting portion of the propagated core reset.
# Pin names and the complete endpoint set are verified on both traversals.
# Preserve exact checks for the original 6616bd0 experiment. The retimed
# checkpoint passes its separately measured driver and fanout signature.
if {![info exists rst_driver]} {
    set rst_driver _1405931_
    set rst_master AO21x2_ASAP7_75t_R
    set rst_leaves 64023
    set rst_old_buffers 1770
    set rst_old_depth 46
}
proc reset_fanout {} {
    global rst_driver rst_master rst_leaves
    set block [ord::get_db_block]
    set root [$block findInst $rst_driver]
    if {$root eq "NULL" || [[$root getMaster] getName] ne $rst_master} {error "unexpected reset tree root"}
    set rnet [[$root findITerm Y] getNet]
    puts "RESET_TREE root=[$rnet getName] [$root getLocation]"
    set types {}; set depths {}; set kinds {}
    set sinks {}
    set bufs {}
    set seen [dict create]
    set next [list $rnet]
    set level 0
    set depths [dict create]
    set outputs 0
    while {[llength $next]} {
        set current $next
        set next {}
        foreach n $current {
            set name [$n getName]
            if {[$n isSpecial] || [$n getSigType] ne "SIGNAL"} {error "Unexpected net type $name"}
            if {[dict exists $seen $name]} {error "Repeated net $name"}
            dict set seen $name 1
            foreach port [$n getBTerms] {
                puts "PORT [$port getName] level=$level"
                incr outputs
            }
            set drivers 0
            foreach it [$n getITerms] {
                set inst [$it getInst]
                set pin [[$it getMTerm] getName]
                if {[$it getIoType] eq "OUTPUT"} {incr drivers; continue}
                if {[$it getIoType] ne "INPUT"} {error "unexpected IO type $name"}
                set cell [[$inst getMaster] getName]
                if {$pin eq "A" && [string match BUFx*_ASAP7_75t_R $cell]} {
                    lappend bufs $inst
                    lappend next [[$inst findITerm Y] getNet]
                    dict incr types $cell
                } else {
                    lappend sinks $it
                    dict incr kinds $pin
                    dict incr depths $level
                }
            }
            if {$drivers != 1} {error "invalid driver count for $name"}
        }
        incr level
    }
    puts "RESET_TREE buffers=[llength $bufs] types=$types leaves=[llength $sinks] kinds=$kinds outputs=$outputs depth=$depths"
    if {$outputs || [$rnet getName] ne "core_rst_n" || [llength $sinks] != $rst_leaves} {
        error "Wrong chip or reset configuration"
    }
    set names {}
    foreach it $sinks {
        lappend names "[[$it getInst] getName]/[[$it getMTerm] getName]"
    }
    return [list $rnet $bufs $sinks [lsort $names] $depths]
}

# Partition by the longer dimension, splitting twice per buffer level.
proc reset_halves {loads} {
    set x [lsort -integer -index 0 $loads]
    set y [lsort -integer -index 1 $loads]
    if {[lindex $y end 1]-[lindex $y 0 1] > [lindex $x end 0]-[lindex $x 0 0]} {set x $y}
    set mid [expr {[llength $x]/2}]
    return [list [lrange $x 0 $mid-1] [lrange $x $mid end]]
}

proc reset_branch {parent loads depth} {
    global block reset_num root_x root_y rst_leaves
    set id [incr reset_num]
    set drive [lindex {12 24 24 16f 12 8 8} $depth]
    set master [[ord::get_db] findMaster BUFx${drive}_ASAP7_75t_R]
    if {$master eq "NULL"} {error "Reset cell unavailable"}
    set buf [odb::dbInst_create $block $master lpx_rst_buf_$id]
    set out [odb::dbNet_create $block lpx_rst_net_$id]
    if {$buf eq "NULL" || $out eq "NULL"} {error "Reset name collision"}
    set x 0
    set y 0
    set count [llength $loads]
    foreach load $loads {
        incr x [lindex $load 0]
        incr y [lindex $load 1]
    }
    set x [expr {$x/$count}]
    set y [expr {$y/$count}]
    if {$depth == 0} {set x $root_x; set y $root_y}
    $buf setLocation $x $y
    $buf setPlacementStatus PLACED
    [$buf findITerm A] connect $parent
    [$buf findITerm Y] connect $out
    if {$depth == 6} {
        if {$count < $rst_leaves/4096 || $count > ($rst_leaves+4095)/4096} {error "Unexpected leaf size"}
        foreach load $loads {
            set it [lindex $load 2]
            $it disconnect
            $it connect $out
        }
    } else {
        foreach half [reset_halves $loads] {
            foreach quad [reset_halves $half] {reset_branch $out $quad [expr {$depth+1}]}
        }
    }
}
set block [ord::get_db_block]
lassign [reset_fanout] rnet old sinks before depths
if {[llength $old] != $rst_old_buffers || [tcl::mathfunc::max {*}[dict keys $depths]] != $rst_old_depth} {error "Unexpected CTS checkpoint"}
set loads {}
foreach it $sinks {
    lassign [[$it getInst] getLocation] x y
    lappend loads [list $x $y $it]
}
lassign [[$block findInst $rst_driver] getLocation] root_x root_y
set reset_num 0
reset_branch $rnet $loads 0
set unused {}
foreach buf $old {
    set n [[$buf findITerm Y] getNet]
    lappend unused $n
    odb::dbInst_destroy $buf
}
foreach n $unused {
    if {[llength [$n getITerms]] || [llength [$n getBTerms]]} {error "Still connected [$n getName]"}
    odb::dbNet_destroy $n
}
global_connect
lassign [reset_fanout] new_root new_bufs new_sinks after new_depths
if {$before ne $after || [llength $new_bufs] != 5461 || [dict get $new_depths 7] != $rst_leaves} {
    error "Inconsistent reset fanout"
}
puts "RESET_TREE_VERIFIED count=[llength $after] depth=7"
detailed_placement
check_placement
write_db /work/reset.odb
write_sdc /work/reset.sdc
