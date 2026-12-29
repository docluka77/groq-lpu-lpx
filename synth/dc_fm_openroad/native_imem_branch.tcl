# Rebranch the existing post-CTS buffer without editing placement or changing cell count.
set pin [[$block findInst clkbuf_0_clk_regs] findITerm A]
if {[[$pin getNet] getName] ne "clk_regs"} {error "unexpected old register clock"}
set parent_net [$block findNet net25239]
if {$parent_net eq "NULL" || [$parent_net getSigType] ne "CLOCK"} {error "missing shared clock"}
$pin disconnect
$pin connect $parent_net
puts "IMEM_BRANCH clkbuf_0_clk_regs/A from clk_regs to [$parent_net getName]"
set_propagated_clock [all_clocks]
estimate_parasitics -placement
report_worst_slack -max -digits 4
report_worst_slack -min -digits 4
puts "NATIVE_CHECKPOINT post_cts register clock branch ECO with original placement"
global_route -guide_file /work/route.guide -congestion_iterations 40 -allow_congestion -verbose
estimate_parasitics -global_routing
source /work/metrics.tcl
