# Operate only on the new in-memory copy of the verified delay checkpoint.
# Never remove the first or last buffer. Skip branched or previously
# reshaped sections, retaining at least six cells on every chain.
set block [ord::get_db_block]
set removed 0
set changed 0
proc shorten_dot {name budget} {
    global block removed changed
    set port [$block findBTerm $name]
    if {$port eq "NULL" || [$port getIoType] ne "INPUT"} {error "Unexpected DOT port $name"}
    set net [$port getNet]
    set chain {}
    while {1} {
        if {[$net getSigType] ne "SIGNAL"} {error "Non-data net $name"}
        set iterms [$net getITerms]
        if {[llength $iterms] + [llength [$net getBTerms]] != 2} {break}
        set sinks {}
        foreach it $iterms {
            if {[$it getIoType] eq "INPUT"} {lappend sinks $it}
        }
        if {[llength $sinks] != 1} {break}
        set it [lindex $sinks 0]
        set cell [$it getInst]
        if {![regexp {^(lpx_hold_[0-9]+)_src$} [$cell getName] _ stem]} {break}
        if {![string match BUFx*_ASAP7_75t_R [[$cell getMaster] getName]] ||
            [[$it getMTerm] getName] ne "A"} {error "Invalid buffer $stem"}
        set net [[$cell findITerm Y] getNet]
        if {[$net getName] ne $stem || [llength $chain]>56} {error "Unexpected chain $stem"}
        lappend chain $cell
    }
    set n [expr {min($budget, [llength $chain]-6)}]
    if {$n < 1} {return}
    set source [[[lindex $chain 1] findITerm Y] getNet]
    set next [[lindex $chain [expr {$n+2}]] findITerm A]
    set discard {}
    foreach cell [lrange $chain 2 [expr {$n+1}]] {
        if {[[$cell getMaster] getName] ne "BUFx2_ASAP7_75t_R"} {error "Non-local stage in $name"}
        lappend discard [[$cell findITerm Y] getNet]
    }
    $next disconnect
    $next connect $source
    foreach cell [lrange $chain 2 [expr {$n+1}]] {odb::dbInst_destroy $cell}
    foreach old $discard {
        if {[llength [$old getITerms]] || [llength [$old getBTerms]]} {error "Live net $name"}
        odb::dbNet_destroy $old
    }
    incr removed $n
    incr changed
    puts "DOT_SHORTEN $name old=[llength $chain] remove=$n"
}
source ./available.tcl
if {$removed < 1} {error "No safe DOT branches"}
puts "SHORTEN_DONE ports=$changed removed=$removed"
global_connect
detailed_placement
check_placement
write_db ./delay.odb
write_sdc ./delay.sdc
