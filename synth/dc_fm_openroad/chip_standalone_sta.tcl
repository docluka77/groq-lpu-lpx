# Standalone OpenSTA, dual corner, original chip SDC, no placement/area model.
set work $::env(OR_OUT)
set pdk $::env(OR_ASAP7_PDK)
define_corners tt ss
foreach corner {tt ss} {
    set libs [lsort [glob "$pdk/lib_unpacked/*_RVT_[string toupper $corner]_nldm*.lib"]]
    if {[llength $libs] != 5} {error "Unexpected Liberty set"}
    foreach lib $libs {read_liberty -corner $corner $lib}
}
read_verilog $::env(OR_NETLIST)
link_design groq_lpu_chip_top
read_sdc $work/map.sdc
set core_in 0
set core_out 0
set host_in 0
set host_out 0
foreach p [all_inputs] {
    set n [get_full_name $p]
    if {$n in {clk core_clk s_axis_aclk rst_n core_rst_n s_axis_aresetn}} {continue}
    if {[string match s_axis_t* $n]} {incr host_in} else {incr core_in}
}
foreach p [all_outputs] {
    if {[string match s_axis_t* [get_full_name $p]]} {incr host_out} else {incr core_out}
}
puts "ASAP7_IO core_in=$core_in core_out=$core_out host_in=$host_in host_out=$host_out"
source $work/targets.tcl
set telem [get_ports {csr_prdata_o[24] csr_prdata_o[25] csr_prdata_o[26] csr_prdata_o[27] csr_prdata_o[28] csr_prdata_o[29]}]
if {[llength $mxm_pc]!=32 || [llength $pc101]!=1 || [llength $telem]!=6} {
    error "Incomplete PC or telemetry target set"
}
foreach corner {tt ss} {
    report_checks -corner $corner -path_delay max -through $pc101 -to $telem -digits 4 > $work/${corner}_pc101.rpt
    report_checks -corner $corner -path_delay max -through $mxm_pc -to $telem -digits 4 > $work/${corner}_pc.rpt
    report_checks -corner $corner -path_delay max -to $telem -digits 4 > $work/${corner}_telemetry.rpt
}
puts "ASAP7_STANDALONE_STA_DONE"
exit
