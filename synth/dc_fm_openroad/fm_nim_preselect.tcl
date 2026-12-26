# No black boxes, constants, state mapping overrides, or user matches.
set_host_options -max_cores 1
set hdlin_sverilog_std 2017
set hdlin_auto_top false
set verification_failing_point_limit 20
set files [split $::env(NIM_SOURCES)]
set params P_MEM_ADDR_W=3,P_MXM_ENABLE_FP8=0,P_MXM_ENABLE_FP16=0,P_VXM_PIPE_STAGE=1,P_PC_ROW=1
set search_path [list ref ref/rtl ref/sram_ip]
read_sverilog -r -define {SYNTHESIS} $files
set_top -parameter $params r:/WORK/groq_lpu_top
set search_path [list impl impl/rtl impl/sram_ip]
read_sverilog -i -define {SYNTHESIS} $files
set_top -parameter $params i:/WORK/groq_lpu_top
match
report_matched_points > matched.rpt
report_unmatched_points > unmatched.rpt
set result [verify]
report_failing_points > failing.rpt
report_passing_points > passing.rpt
if {$result != 1} {exit 1}
puts "NIM_PRESELECT_RTL_PASS"
exit
