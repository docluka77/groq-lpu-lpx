set verification_datapath_effort_level low
set verification_timeout_limit 2:10:00
set f [open ops.names r]
set f2 [open arith_pins.rpt w]
set all_r {}
while {[gets $f line]>=0} {
    lassign $line op rport iport bit expected
    set rpin "r:/WORK/$top/$op/$rport\[$bit\]"
    set ipin "i:/WORK/$top/$op/$iport\[$bit\]"
    set rn [find_nets -of_objectID $rpin -type pin]
    set in [find_nets -of_objectID $ipin -type pin]
    set gate "i:/WORK/$top/$expected"
    if {[llength $rn]!=1 || [lindex $rn 0] eq "0" || [lsearch -exact $in $gate]<0} {
        puts "BAD_BIND $line : $rn $in";exit 2
    }
    set rtl_cut_net [lindex $rn 0]
    if {[dict exists $all_r $rtl_cut_net]} {puts "DUPLICATE $rtl_cut_net";exit 2}
    dict set all_r $rtl_cut_net 1
    puts $f2 "$line $rtl_cut_net $gate"
}
close $f;close $f2
if {[dict size $all_r]!=6144} {exit 2}
puts "OPERATORS_BOUND 6144"
set f [open arith_pins.rpt r]
while {[gets $f line]>=0} {
    lassign $line op rp ip bit expected rtl_cut_net gate
    if {![set_cutpoint -type net $rtl_cut_net] || ![set_cutpoint -type net $gate]} {puts "MISSING_CUT $line";exit 2}
    if {![set_user_match -type net -noninverted $rtl_cut_net $gate]} {puts "MISSING_MATCH $line";exit 2}
}
close $f
for {set bit 0} {$bit<1024} {incr bit} {
    foreach side {r i} {
        set net "${side}:/WORK/$top/matrix_words\[$bit\]"
        if {![set_cutpoint -type net $net]} {puts "MISSING_CUT $net";exit 2}
    }
}
report_cutpoints > cutpoints.rpt
match
report_black_boxes > black_boxes.rpt
report_unmatched_points > unmatched.rpt
report_dont_verify_points > final_exclusions.rpt
report_verify_points > final_selection.rpt
set verification_effort_level Low
set verification_timeout_limit 2:30:00
set ok [verify]
report_unmatched_points > after.rpt
report_failing_points > failing.rpt
report_aborted_points > aborted.rpt
report_unverified_points > remaining.rpt
report_passing_points > passing.rpt
report_status > complete_status.rpt
if {$ok != 1} {exit 1}
puts "FM_OUTER_WITH_CUTS top=$top"
exit 0
