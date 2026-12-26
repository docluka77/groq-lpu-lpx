# Verify the two supplied designs with unrestricted modes and no manual matches.
# The launcher records whether two 32-bit arithmetic operands are symbolic inputs.
set_host_options -max_cores 1
set hdlin_sverilog_std 2017
set hdlin_auto_top false
set verification_failing_point_limit 20
set verification_merge_duplicated_registers false
set top groq_mxfp8_nvfp4_dot_engine
read_sverilog -r -define {SYNTHESIS} [list ref/rtl/$top.sv]
set_top -parameter P_LANES=16 r:/WORK/$top
read_sverilog -i -define {SYNTHESIS} [list impl/rtl/$top.sv]
set_top -parameter P_LANES=16 i:/WORK/$top
match
report_matched_points > matched.rpt
report_unmatched_points > unmatched.rpt
set result [verify]
report_failing_points > failing.rpt
report_passing_points > passing.rpt
if {$result != 1} {exit 1}
puts "DOT_$::env(DOT_LEC_KIND)_VERIFY_SUCCEEDED"
exit
