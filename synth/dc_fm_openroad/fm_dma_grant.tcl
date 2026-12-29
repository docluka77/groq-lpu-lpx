# Direct RTL comparison. No user matches, case analysis or arithmetic cuts.
set_host_options -max_cores 1
set hdlin_sverilog_std 2017
set hdlin_auto_top false
set width $::env(DMA_WIDTH)
if {$width ni {3 10 16}} {error "unknown address width"}
set params P_MEM_ADDR_W=$width,P_RING_DEPTH=4,P_BANK_ID_W=2
foreach side {r i} dir {ref impl} {
  set search_path [list $dir]
  read_sverilog -$side -define {SYNTHESIS} groq_pcie_c2c_dma.sv
  set_top -parameter $params ${side}:/WORK/groq_pcie_c2c_dma
}
match
report_matched_points > matched.rpt
report_unmatched_points > unmatched.rpt
set ok [verify]
report_failing_points > failing.rpt
report_passing_points > passing.rpt
if {$ok != 1} {exit 1}
puts "DMA_GRANT_RTL_PASS width=$width"
exit
