# OpenDB may import literal constants as POWER/GROUND on one_/zero_.
# These special values alone are not drivers in the exported Verilog.
proc materialize_asap7_ties {placed} {
    set block [ord::get_db_block]
    if {$placed} {set core [$block getCoreArea]}
    foreach {name sig cell pin} {
        one_ POWER TIEHIx1_ASAP7_75t_R H
        zero_ GROUND TIELOx1_ASAP7_75t_R L
    } {
        set net [$block findNet $name]
        if {$net eq "NULL"} {continue}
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
                set tag lpx_tie_${name}${i}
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
