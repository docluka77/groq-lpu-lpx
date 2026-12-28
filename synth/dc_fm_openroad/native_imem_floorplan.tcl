set_thread_count 1
read_db /base/macro_floorplan.odb
set block [ord::get_db_block]
# Check the 8 x 16 x 4 layout and every physical tie before placement.
if {[$block getName] ne "groq_native_imem"} {error "unexpected design"}
set core [$block getCoreArea]
set rects {}
set tied {}
set counts {}
foreach net [$block getNets] {
    if {[regexp {(^|/)(zero_|one_)$} [$net getName]]} {error "unmaterialized literal"}
}
foreach inst [$block getInsts] {
    set typ [[$inst getMaster] getName]
    if {$typ eq "fakeram7_2048x39"} {
        set name [string map [list "\\" ""] [$inst getName]]
        if {![regexp {^banks\[([0-7])\]\.bank/hard\.depth\[([0-9]+)\]\.width\[([0-3])\]\.ram$} $name _ b d w]
            || $d>15 || [dict exists $rects $name]} {error "unexpected bank $name"}
        set box [$inst getBBox]
        set x [$box xMin]
        set y [$box yMin]
        set r [$box xMax]
        set t [$box yMax]
        if {$x<[$core xMin] || $y<[$core yMin] || $r>[$core xMax] || $t>[$core yMax] ||
            ![$inst isFixed]} {error "macro outside core or unfixed"}
        dict for {k rect} $rects {
            lassign $rect x0 y0 x1 y1
            if {$x<$x1 && $y<$y1 && $r>$x0 && $t>$y0} {error "overlap $k $name"}
        }
        dict set rects $name [list $x $y $r $t]
        for {set bit 0} {$bit<39} {incr bit} {
            set pin [$inst findITerm "wd_in\[$bit\]"]
            set net [$pin getNet]
            if {$net eq "NULL" || [$net getSigType] ne "SIGNAL"} {error "missing SRAM data"}
            set padded [expr {$w==3 && $bit>=27}]
            if {!$padded} {
                if {[string match lpx_tie_* [$net getName]]} {error "live data tied"}
                continue
            }
            if {[llength [$net getITerms]]!=2} {error "shared padding net"}
            foreach other [$net getITerms] {
                if {$other eq $pin} {continue}
                set src [$other getInst]
                if {[[$src getMaster] getName] ne "TIELOx1_ASAP7_75t_R" ||
                    [[$other getMTerm] getName] ne "L"} {error "padding polarity"}
                dict set tied $src 1
            }
        }
    } elseif {$typ in {TIELOx1_ASAP7_75t_R TIEHIx1_ASAP7_75t_R}} {
        set output [expr {$typ eq "TIELOx1_ASAP7_75t_R" ? "L" : "H"}]
        set net [[$inst findITerm $output] getNet]
        if {[$net getSigType] ne "SIGNAL" ||
            [llength [$net getITerms]]+[llength [$net getBTerms]]!=2} {error "tie fanout"}
        dict incr counts $output
    }
}
if {[dict size $rects]!=512 || [dict size $tied]!=1536 ||
    [dict get $counts L]!=1589 || [dict get $counts H]!=952} {error "population mismatch"}
puts "IMEM_FLOORPLAN_OK macros=[dict size $rects] padding=[dict size $tied] ties=$counts"
exit
