restore_session saved.fss
set_host_options -max_cores 1
report_status > restored_status.rpt
report_cutpoints > cutpoints.rpt
report_black_boxes > black_boxes.rpt
report_unmatched_points > unmatched.rpt
report_dont_verify_points > final_exclusions.rpt
report_verify_points > final_selection.rpt
set verification_timeout_limit 3:15:00
set verification_effort_level High
set verification_datapath_effort_level high
set ok [verify -incremental]
report_unmatched_points > after.rpt
report_failing_points > failing.rpt
report_aborted_points > aborted.rpt
report_unverified_points > remaining.rpt
report_passing_points > passing.rpt
report_status > complete_status.rpt
if {$ok != 1} {exit 1}
puts "FM_EQUIV_PASS top=groq_native_lpu_link"
exit 0
