# All boundary points are compare points. No constant, input or don't-verify overrides.
set verification_timeout_limit 0:55:00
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
report_dont_verify_points > exclusions.rpt
puts "CUT_MATCHED"
# Prioritize the original point set, then remove the selection and verify everything.
foreach kind {pin port cell} {
    set f [open "$kind.names" r]
    set names [split [string trim [read $f]] "\n"]
    close $f
    puts "ORIGINAL $kind [llength $names]"
    for {set k 0} {$k<[llength $names]} {incr k 1024} {
        set chunk [lrange $names $k [expr {$k+1023}]]
        set_verify_points -type $kind $chunk
    }
}
report_verify_points > first_selection.rpt
set verification_effort_level Super_Low
set verification_timeout_limit 0:32:00
set partial [verify]
report_status > first_status.rpt
report_unverified_points > first_remaining.rpt
report_aborted_points > first_aborted.rpt
report_passing_points > first_passing.rpt
report_failing_points > first_failing.rpt
puts "PHASE1_RC $partial"
remove_verify_points -all
report_verify_points > final_selection.rpt
report_dont_verify_points > final_exclusions.rpt
set verification_effort_level Low
set verification_timeout_limit 0:55:00
set ok [verify -incremental]
report_unmatched_points > after.rpt
report_failing_points > failing.rpt
report_aborted_points > aborted.rpt
report_unverified_points > remaining.rpt
report_passing_points > passing.rpt
report_status > complete_status.rpt
if {$ok != 1} {exit 1}
puts "FM_OUTER_WITH_CUTS top=$top"
exit 0
