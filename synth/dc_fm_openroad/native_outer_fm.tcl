# Check the logic above linear32 and seven separately verified leaf types.
set top $::env(FM_TOP)
set_host_options -max_cores 1
set search_path [list . rtl sram_ip]
set hdlin_sverilog_std 2017
set hdlin_auto_top false
set synopsys_auto_setup true
set_svf [split $::env(FM_SVF)]
set verification_failing_point_limit 10
read_sverilog -r -define {SYNTHESIS SYNTH_ASAP7_SRAM} [split $::env(FM_RTL_FILES)]
set_black_box r:/WORK/fakeram7_2048x39
set_black_box r:/WORK/groq_linear32_P_PROGRAM1
set_black_box r:/WORK/groq_native_rows
set_black_box r:/WORK/groq_native_rows_W8
set_black_box r:/WORK/groq_q12_exp
set_black_box r:/WORK/groq_q12_div
set_black_box r:/WORK/groq_vxm_q12_lane
set_black_box r:/WORK/groq_q12_root
set_black_box r:/WORK/groq_sxm_slice_P_ELEM_BITS32_P_STREAM_WIDTH512
set_top r:/WORK/$top
read_db -i "$::env(GROQ_SYN_ROOT)/libraries/syn/class.db"
read_sverilog -i native_fakeram_bb.sv
read_verilog -i $::env(FM_GATE_NETLIST)
set_black_box i:/WORK/fakeram7_2048x39
set_black_box i:/WORK/groq_linear32_P_PROGRAM1
set_black_box i:/WORK/groq_native_rows
set_black_box i:/WORK/groq_native_rows_W8
set_black_box i:/WORK/groq_q12_exp
set_black_box i:/WORK/groq_q12_div
set_black_box i:/WORK/groq_vxm_q12_lane
set_black_box i:/WORK/groq_q12_root
set_black_box i:/WORK/groq_sxm_slice_P_ELEM_BITS32_P_STREAM_WIDTH512
set_top i:/WORK/$top
proc packed {name rows width} {
    global top
    for {set r 0} {$r<$rows} {incr r} {
        for {set b 0} {$b<$width} {incr b} {
            set idx [expr {$r*$width+$b}]
            set_user_match -type port "r:/WORK/$top/$name\[$r\]\[$b\]" "i:/WORK/$top/$name\[$idx\]"
        }
    }
}
if {$top eq "groq_native_params"} {packed lut_o 16 32; packed index_i 16 11}
if {$top eq "groq_native_imem"} {packed slots_o 8 144}
if {$top eq "groq_native_cluster"} {packed tokens_i 16 9}
report_black_boxes > pre_match_boxes.rpt
set f [open pre_match_boxes.rpt r];set report [read $f];close $f
if {[regexp -all {Instances : 656 of 656} $report]!=2 || [regexp -all {Instances : 1 of 1} $report]!=6 || [regexp -all {Instances : 50 of 50} $report]!=2 || [regexp -all {Instances : 12 of 12} $report]!=2 || [regexp -all {Instances : 16 of 16} $report]!=6 || [regexp -all {:/WORK/groq_native_cluster/mac\s} $report]!=2} {puts "BAD_OUTER_BOUNDARY";exit 1}
puts "OUTER_BOUNDARY_OK"
match
report_black_boxes > black_boxes.rpt
report_unmatched_points > unmatched.rpt
set ok [verify]
if {$ok != 1} {
    report_failing_points > failing.rpt
    report_aborted_points > aborted.rpt
    exit 1
}
puts "FM_OUTER_VERIFY top=$top"
exit 0
