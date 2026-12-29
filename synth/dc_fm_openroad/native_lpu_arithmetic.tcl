if {$mat} {exit 2}
set verification_datapath_effort_level low
set verification_timeout_limit 1:00:00
set definition ":/WORK/groq_mxm_slice_16_8_128_32_2_1_1"
set report [open mxm_pins.rpt w]
set used {}
foreach mxm {u_mxm_e u_mxm_w} {
    set node ":/WORK/$top/u_core/$mxm"
    set f [open ops.names r]
    while {[gets $f line]>=0} {
        lassign $line op port bit expected
        set pin "$definition/$op/$port\[$bit\]"
        set rn [find_nets -of_objectID "r$pin" -type pin]
        set in [find_nets -of_objectID "i$pin" -type pin]
        set gate "i$definition/$expected"
        if {[llength $rn]!=1 || [lindex $rn 0] eq "0" || [lsearch -exact $in $gate]<0} {
            puts "BAD_BIND $line : $rn $in";exit 2
        }
        set reference_net [string map [list $definition $node] [lindex $rn 0]]
        set gate "i$node/$expected"
        if {[dict exists $used $reference_net]} {puts "DUPLICATE $reference_net";exit 2}
        dict set used $reference_net 1
        puts $report "$mxm $line $reference_net $gate"
    }
    close $f
    for {set col 0} {$col<16} {incr col} {
        for {set row 0} {$row<16} {incr row} {
            for {set bit 0} {$bit<16} {incr bit} {
                set suffix "$node/gen_multiprec_array.pe_prod16\[$col\]\[$row\]\[$bit\]"
                if {[dict exists $used "r$suffix"]} {exit 2}
                dict set used "r$suffix" 1
                puts $report "$mxm pe_prod16 $col $row $bit r$suffix i$suffix"
            }
        }
    }
}
close $report
if {[dict size $used]!=21248} {exit 2}
puts "MXM_BIND 21248"
set f [open mxm_pins.rpt r]
while {[gets $f line]>=0} {
    lassign $line mxm op field1 field2 field3 rtl_net gate_net
    if {![set_cutpoint -type net $rtl_net] || ![set_cutpoint -type net $gate_net]} {
        puts "MISSING_CUT $line";exit 2
    }
    if {![set_user_match -type net -noninverted $rtl_net $gate_net]} {puts "MISSING_MATCH $line";exit 2}
}
close $f
report_cutpoints > cutpoints.rpt
match
report_black_boxes > black_boxes.rpt
report_unmatched_points > unmatched.rpt
report_dont_verify_points > final_exclusions.rpt
report_verify_points > final_selection.rpt
set verification_effort_level Low
set verification_timeout_limit 2:15:00
set ok [verify]
report_unmatched_points > after.rpt
report_failing_points > failing.rpt
report_aborted_points > aborted.rpt
report_unverified_points > remaining.rpt
report_passing_points > passing.rpt
report_status > complete_status.rpt
if {$ok != 1} {exit 1}
puts "FM_EQUIV_PASS top=$top"
exit 0
