# Synopsys Formality (X-2025.06) RTL vs Gate Netlist Formal Equivalence Check
# Environment variables: FM_TOP, FM_RTL_FILES, FM_GATE_NETLIST, FM_OUT, FM_LIB_MODE (dc_db | sg13_v), FM_PARAMS (optional)
set syn_root "/home/heyiran/synopsys-dc/syn/X-2025.06-SP4"
set top $::env(FM_TOP)
set out_dir $::env(FM_OUT)
set lib_mode $::env(FM_LIB_MODE)
file mkdir $out_dir

set_host_options -max_cores 2
set search_path [list . rtl sram_ip]
set hdlin_sverilog_std 2017
set hdlin_auto_top false
set verification_failing_point_limit 20
set sv_files [split $::env(FM_RTL_FILES) " "]

# Reference container (RTL) — direct structural + functional matching (no SVF hang)
set synopsys_auto_setup false
read_sverilog -r -define {SYNTHESIS} $sv_files
if {[info exists ::env(FM_PARAMS)] && $::env(FM_PARAMS) ne ""} {
    set_top -parameter $::env(FM_PARAMS) "r:/WORK/$top"
} else {
    set_top "r:/WORK/$top"
}

# Implementation container (Gate Netlist)
if {$lib_mode eq "dc_db"} {
    read_db -i "$syn_root/libraries/syn/class.db"
} elseif {$lib_mode eq "sg13_v"} {
    read_verilog -i -define {FUNCTIONAL} "$::env(VIEWS)/sg13g2_stdcell.v"
}
read_verilog -i $::env(FM_GATE_NETLIST)
set_top "i:/WORK/$top"

# Explicit 2D-to-1D packed port mapping for groq_icu_slice (Verilog gate netlist flattens 2D ports)
if {$top eq "groq_icu_slice"} {
    for {set s 0} {$s < 8} {incr s} {
        for {set b 0} {$b < 144} {incr b} {
            set idx [expr {$s * 144 + $b}]
            set_user_match -type port "r:/WORK/$top/imem_vliw_bundle_i\[$s\]\[$b\]"  "i:/WORK/$top/imem_vliw_bundle_i\[$idx\]"
            set_user_match -type port "r:/WORK/$top/slice_vliw_bundle_o\[$s\]\[$b\]" "i:/WORK/$top/slice_vliw_bundle_o\[$idx\]"
        }
        for {set b 0} {$b < 16} {incr b} {
            set idx [expr {$s * 16 + $b}]
            set_user_match -type port "r:/WORK/$top/pc_slice_o\[$s\]\[$b\]"        "i:/WORK/$top/pc_slice_o\[$idx\]"
            set_user_match -type port "r:/WORK/$top/slice_nop_timer_o\[$s\]\[$b\]" "i:/WORK/$top/slice_nop_timer_o\[$idx\]"
        }
    }
}

match
report_matched_points > "$out_dir/matched.rpt"
report_unmatched_points > "$out_dir/unmatched.rpt"
set status [verify]
report_failing_points > "$out_dir/failing.rpt"
report_passing_points > "$out_dir/passing.rpt"

if {$status == 1} {
    puts "FM_EQUIV_PASS top=$top mode=$lib_mode"
    exit 0
} else {
    puts "FM_EQUIV_FAIL top=$top mode=$lib_mode status=$status"
    exit 1
}
