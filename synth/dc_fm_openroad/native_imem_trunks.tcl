# Keep original M2 access, reserve M2-M7 over the interiors of all eight slots.
set walls 0
set clearance [expr {4*$dbu}]
foreach inst [$block getInsts] {
    if {[[$inst getMaster] getName] ne "groq_native_slot"} {continue}
    set box [$inst getBBox]
    set xl [expr {[$box xMin]+$clearance}]
    set yl [expr {[$box yMin]+$clearance}]
    set xh [expr {[$box xMax]-$clearance}]
    set yh [expr {[$box yMax]-$clearance}]
    foreach plane {M2 M3 M4 M5 M6 M7} {
        set layer [[ord::get_db_tech] findLayer $plane]
        if {$layer eq "NULL"} {error "missing layer $plane"}
        set obs [odb::dbObstruction_create $block $layer $xl $yl $xh $yh]
        if {$obs eq "NULL"} {error "failed to reserve $plane"}
        incr walls
    }
}
if {$walls!=48} {error "wrong obstruction count $walls"}
puts "SLOT_TRUNKS obstructions=$walls edge_um=4"
