# All-instance Boolean equivalence. No RTL hierarchy or black-box boundaries.
set_host_options -max_cores 1
set hdlin_auto_top false
set verification_failing_point_limit 20
set verification_inversion_push true
set synopsys_auto_setup false
foreach side {r i} {
    if {$side eq "i" || $::env(FM_REF_MAPPED) eq "1"} {
        foreach lib $::env(FM_ASAP7_STD_V) {read_verilog -$side $lib}
    }
    if {$side eq "r"} {
        read_verilog -r $::env(FM_REFERENCE)
    } else {
        read_verilog -i $::env(FM_IMPLEMENTATION)
    }
    set_top $side:/WORK/$::env(FM_TOP)
}
match
report_unmatched_points > unmatched.rpt
set ok [verify]
report_failing_points > failing.rpt
report_passing_points > passing.rpt
if {$ok != 1} {exit 1}
puts "ASAP7_NET_EQUIV_PASS $::env(FM_TOP)"
exit
