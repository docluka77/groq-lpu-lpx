# RTL vs class.db gates. Both containers share only the SRAM contract.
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
set_top r:/WORK/$top
read_db -i "$::env(GROQ_SYN_ROOT)/libraries/syn/class.db"
read_sverilog -i native_fakeram_bb.sv
read_verilog -i $::env(FM_GATE_NETLIST)
set_black_box i:/WORK/fakeram7_2048x39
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
match
report_black_boxes > black_boxes.rpt
report_unmatched_points > unmatched.rpt
set ok [verify]
if {$ok != 1} {
    report_failing_points > failing.rpt
    report_aborted_points > aborted.rpt
    exit 1
}
puts "FM_EQUIV_PASS top=$top"
exit 0
