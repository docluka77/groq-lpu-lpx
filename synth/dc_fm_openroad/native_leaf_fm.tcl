set top $::env(FM_TOP)
set_host_options -max_cores 1
set search_path [list . rtl sram_ip]
set hdlin_sverilog_std 2017
set hdlin_auto_top false
set synopsys_auto_setup true
set_svf $::env(FM_SVF)
set verification_failing_point_limit 10
read_sverilog -r -define {SYNTHESIS SYNTH_ASAP7_SRAM} [split $::env(FM_RTL_FILES)]
if {$top eq "groq_native_rows_W8"} {
    set_top -parameter W=8 r:/WORK/groq_native_rows
} elseif {$top eq "groq_sxm_slice_P_ELEM_BITS32_P_STREAM_WIDTH512"} {
    set_top -parameter P_ELEM_BITS=32,P_STREAM_WIDTH=512 r:/WORK/groq_sxm_slice
} else {
    set_top r:/WORK/$top
}
read_db -i "$::env(GROQ_SYN_ROOT)/libraries/syn/class.db"
read_verilog -i $::env(FM_GATE_NETLIST)
set_top i:/WORK/$top
match
report_black_boxes > black_boxes.rpt
report_unmatched_points > unmatched.rpt
set ok [verify]
if {$ok != 1} {
    report_failing_points > failing.rpt
    report_aborted_points > aborted.rpt
    exit 1
}
puts "FM_LEAF_PASS top=$top"
exit 0
