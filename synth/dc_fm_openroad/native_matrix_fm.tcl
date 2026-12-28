# The LPU proof retains the full core. The matrix proof checks the eight
# link interfaces and the rest of linear32, including the kernel SRAM pins.
set top $::env(FM_TOP)
set mat [expr {$top eq "groq_linear32"}]
set_host_options -max_cores 1
set search_path [list . rtl sram_ip]
set hdlin_sverilog_std 2017
set hdlin_auto_top false
set synopsys_auto_setup true
if {$mat} {set_svf [split $::env(FM_SVF)]}
set verification_failing_point_limit 10
read_sverilog -r -define {SYNTHESIS SYNTH_ASAP7_SRAM} [split $::env(FM_RTL_FILES)]
set_black_box r:/WORK/fakeram7_2048x39
if {$mat} {
    set_black_box r:/WORK/groq_native_lpu_link
    set_top -parameter P_PROGRAM=1 r:/WORK/$top
    set top groq_linear32_P_PROGRAM1
} else {
    set_top r:/WORK/$top
}
read_db -i "$::env(GROQ_SYN_ROOT)/libraries/syn/class.db"
read_sverilog -i native_fakeram_bb.sv
read_verilog -i $::env(FM_GATE_NETLIST)
set_black_box i:/WORK/fakeram7_2048x39
if {$mat} {set_black_box i:/WORK/groq_native_lpu_link}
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
if {$mat} {
    packed dots_o 32 32
} else {
    packed imem_vliw_bundle_i 8 144
    packed pc_slice_o 8 16
    packed slice_vliw_bundle_o 8 144
    packed pc_row_o 8 8
}
report_black_boxes > pre_match_boxes.rpt
set f [open pre_match_boxes.rpt r]
set report [read $f]
close $f
if {$mat && [regexp -all {Instances : 8 of 8} $report] != 2} {puts "BAD_LINKS";exit 1}
if {[regexp -all {Instances : 32 of 32} $report] != 2} {puts "BAD_MEM";exit 1}
puts "BOUNDARY_OK $top"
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
