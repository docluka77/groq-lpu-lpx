# OpenDB may import literal constants as POWER/GROUND on one_/zero_.
# These special values alone are not drivers in the exported Verilog.
proc materialize_asap7_ties {placed} {
    set block [ord::get_db_block]
    if {$placed} {set core [$block getCoreArea]}
    # Hierarchical imports retain one supply-like literal net per scope.
    # Collect first, then mutate. Never touch special or unrelated supply nets.
    set literals {}
    foreach net [$block getNets] {
        set name [$net getName]
        if {[regexp {(^|/)(one_|zero_)$} $name]} {lappend literals $name}
    }
    set scope 0
    foreach name [lsort -dictionary $literals] {
        set net [$block findNet $name]
        set key [lindex [split $name /] end]
        if {$key eq "one_"} {
            lassign {POWER TIEHIx1_ASAP7_75t_R H} sig cell pin
        } else {
            lassign {GROUND TIELOx1_ASAP7_75t_R L} sig cell pin
        }
        set prefix lpx_tie_${key}
        if {$name ne $key} {
            incr scope
            set prefix lpx_tie_h${scope}_${key}
        }
        if {[$net getSigType] ne $sig || [$net isSpecial]} {
            error "Unexpected literal net $name"
        }
        set master [[ord::get_db] findMaster $cell]
        set i 0
        foreach kind {ITerms BTerms} {
            foreach term [$net get$kind] {
                incr i
                if {$kind eq "ITerms"} {
                    if {[[$term getMTerm] getIoType] ne "INPUT"} {error "Unexpected driver on $name"}
                    if {$placed} {lassign [[$term getInst] getLocation] x y}
                } else {
                    if {[$term getIoType] ne "OUTPUT"} {error "Unexpected port on $name"}
                    if {$placed} {
                        set rect [$term getBBox]
                        set x [$rect xMin]
                        set y [$rect yMin]
                    }
                }
                set tag ${prefix}${i}
                if {[$block findNet $tag] ne "NULL" || [$block findInst ${tag}_src] ne "NULL"} {
                    error "Duplicate literal driver $tag"
                }
                set n [odb::dbNet_create $block $tag]
                set inst [odb::dbInst_create $block $master ${tag}_src]
                if {$placed} {
                    set x [expr {max([$core xMin],min($x,[$core xMax]-[$master getWidth]))}]
                    set y [expr {max([$core yMin],min($y,[$core yMax]-[$master getHeight]))}]
                    $inst setLocation $x $y
                    $inst setPlacementStatus PLACED
                }
                [$inst findITerm $pin] connect $n
                $term disconnect
                $term connect $n
            }
        }
        if {[llength [$net getITerms]] || [llength [$net getBTerms]]} {
            error "Incomplete tie conversion on $name"
        }
        odb::dbNet_destroy $net
        puts "ASAP7_TIES $name $cell $i"
    }
}
