# Check every original functional output with shift disabled. The newly
# inserted serial output has no RTL counterpart and is checked by scan DRC.
set_host_options -max_cores 2
set search_path [list . "$::env(REPO)/rtl"]
set top $::env(SCAN_TOP)
set synopsys_auto_setup true
set_svf scan.svf
read_sverilog -r -define {SYNTHESIS} $::env(SCAN_FILES)
set_top r:/WORK/$top
read_db -i "$::env(GROQ_SYN_ROOT)/libraries/syn/class.db"
read_verilog -i scan.v
set_top i:/WORK/$top
set_constant i:/WORK/$top/test_se 0
# CSR reuses wdt_fault_o for scan-out. Keep this functional port in the proof.
if {$top eq "groq_rst_sync"} {
    set_dont_verify_points i:/WORK/$top/test_so
}
match
report_unmatched_points > unmatched.rpt
set ok [verify]
report_passing_points > passing.rpt
report_failing_points > failing.rpt
if {$ok != 1} {exit 1}
exit
