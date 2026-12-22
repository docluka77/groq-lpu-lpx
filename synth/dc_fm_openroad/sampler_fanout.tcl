# Split the data loads reported by the previous route. Keep the clocks
# intact and never clone storage. Only exact supported cells are eligible.
set block [ord::get_db_block]
set db [ord::get_db]
set inputs [open /base/limits.rpt r]
set weak {}
while {[gets $inputs line] >= 0} {
    if {![regexp {^(\S+)/(\S+)\s+.*\(VIOLATED\)} $line _ name pin]} {continue}
    set inst [$block findInst $name]
    if {$inst eq "NULL"} {error "Unknown cell $name"}
    set n [[$inst findITerm $pin] getNet]
    if {[$n getSigType] ne "SIGNAL"} {error "Non-data net [$n getName]"}
    dict set weak [$n getName] $n
}
close $inputs
puts "Weak nets: [dict size $weak]"
if {[dict size $weak] != 24} {error "Unexpected sampler limits report"}
set num 0
dict for {key n} $weak {
    set drivers {}
    set sinks {}
    if {[llength [$n getBTerms]]} {error "IO net $key"}
    foreach t [$n getITerms] {
        set dir [[$t getMTerm] getIoType]
        if {$dir eq "OUTPUT"} {lappend drivers $t} elseif {$dir eq "INPUT"} {
            lassign [[$t getInst] getLocation] x y
            lappend sinks [list $x $y $t]
        } else {error "Unknown pin direction"}
    }
    if {[llength $drivers] != 1} {error "Expected single driver"}
    set d [lindex $drivers 0]
    set orig [$d getInst]
    set master [$orig getMaster]
    set kind [$master getName]
    puts "LIMIT [$orig getName] $kind $key [llength $sinks]"
    incr num
    if {$kind eq "DFFHQNx1_ASAP7_75t_R"} {
        if {![$orig swapMaster [$db findMaster DFFHQNx2_ASAP7_75t_R]]} {error "Swap failed"}
        continue
    }
    if {![regexp {^((AOI21|OAI21|AOI22)x1|NAND2x[12])_ASAP7_75t_R$} $kind]} {error "Unsupported driver $kind"}
    if {[llength $sinks] < 2} {error "no split possible"}
    set sorted [lsort -integer -index 0 $sinks]
    set by_y [lsort -integer -index 1 $sinks]
    if {[lindex $by_y end 1]-[lindex $by_y 0 1] > [lindex $sorted end 0]-[lindex $sorted 0 0]} {set sorted $by_y}
    set tag lpx_fan_${num}
    set clone [odb::dbInst_create $block $master ${tag}_src]
    set split [odb::dbNet_create $block $tag]
    $clone setLocation {*}[$orig getLocation]
    $clone setPlacementStatus PLACED
    foreach it [$orig getITerms] {
        set p [$it getMTerm]
        if {[$p getIoType] eq "INPUT" && [$p getSigType] eq "SIGNAL"} {
            [$clone findITerm [$p getName]] connect [$it getNet]
        }
    }
    [$clone findITerm [[$d getMTerm] getName]] connect $split
    foreach entry [lrange $sorted [expr {[llength $sorted]/2}] end] {
        set t [lindex $entry 2]
        $t disconnect
        $t connect $split
    }
}
global_connect
detailed_placement
