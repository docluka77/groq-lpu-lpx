# Check the complete physical transformation, including the clock branch.
# Both inputs are flat ASAP7 gate netlists from the same sampler build.
set_host_options -max_cores 1
set hdlin_auto_top false
set verification_failing_point_limit 20
set synopsys_auto_setup false
foreach side {r i} {
    foreach lib $::env(FM_ASAP7_STD_V) {
        read_verilog -$side $lib
    }
    if {$side eq "r"} {
        read_verilog -r $::env(SAMPLER_MAPPED)
    } else {
        read_verilog -i $::env(SAMPLER_ROUTED)
    }
    set_top $side:/WORK/groq_spec_sampler_pipe
}
match
report_unmatched_points > unmatched.rpt
set ok [verify]
report_failing_points > failing.rpt
report_passing_points > passing.rpt
if {$ok != 1} {exit 1}
exit
