# Confirm actual OpenDB terminal identity, independently on each edited definition.
set_thread_count 1
set top $::env(FEED_TOP)
set aliases [string match alias_* $top]
set expected [dict get {ecc 65 dma 384 pcs0 16 pcs1 16 alias_mxm0 128 alias_mxm1 128 alias_mxm2 128
    alias_pcs0 162 alias_pcs1 162 alias_ecc0 9 alias_dma0 24 alias_div0 29 alias_head0 199} $top]
set unique $expected
if {$top eq "dma"} {set unique 128}
if {$top eq "alias_dma0"} {set unique 12}
if {$top eq "alias_div0"} {set unique 1}
if {$top eq "alias_head0"} {set unique 33}
set pdk /asap7
read_lef $pdk/lef/asap7_tech_1x_201209.lef
read_lef $pdk/lef/asap7sc7p5t_28_R_1x_220121a.lef
define_corners tt ss
foreach pair {{tt TT} {ss SS}} {
    lassign $pair corner upper
    foreach class {AO INVBUF OA SEQ SIMPLE} {
        set files [glob $pdk/lib_unpacked/asap7sc7p5t_${class}_RVT_${upper}_nldm_*.lib]
        if {[llength $files] != 1} {error "nonunique Liberty view $corner $class"}
        read_liberty -corner $corner [lindex $files 0]
    }
}
read_verilog /work/$top.v
link_design $top
set block [ord::get_db_block]
set ports {}
foreach term [$block getBTerms] {
    set name [string map [list "\\" ""] [$term getName]]
    if {[dict exists $ports $name]} {error "duplicate port $name"}
    dict set ports $name $term
}
set f [open /work/$top.pins r]
set seen {}
set destinations {}
set sources {}
while {[gets $f line] >= 0} {
    lassign [split $line] name in out
    set inst [$block findInst $name]
    if {$inst eq "NULL" || [[$inst getMaster] getName] ne "BUFx2_ASAP7_75t_R"} {
        error "missing buffer $name"
    }
    if {[dict exists $seen $name]} {error "duplicate instance $name"}
    dict set seen $name 1
    foreach pin {A Y} direction {INPUT OUTPUT} label [list $in $out] {
        if {$aliases} {set direction OUTPUT}
        set term [dict get $ports $label]
        set net [$term getNet]
        set iterm [$inst findITerm $pin]
        if {[$term getIoType] ne $direction || $net eq "NULL" || $iterm eq "NULL"
            || [$iterm getNet] ne $net || [llength [$net getBTerms]] != 1} {
            error "incorrect connection $name $pin $label"
        }
        if {$pin eq "Y"} {
            dict set destinations $net 1
        } else {
            if {$aliases} {
                set drivers 0
                foreach it [$net getITerms] {
                    if {[[$it getMTerm] getIoType] eq "OUTPUT"} {incr drivers}
                }
                if {$drivers != 1} {error "expected one source for $label, got $drivers"}
            }
            dict set sources $net 1
        }
    }
}
close $f
if {[dict size $seen] != $expected || [dict size $destinations] != $expected ||
    [dict size $sources] != $unique} {
    error "wrong buffer count or shared nets"
}
puts "NATIVE_FEED_PASS $top buffers=[dict size $seen] sources=[dict size $sources] outputs=[dict size $destinations]"
