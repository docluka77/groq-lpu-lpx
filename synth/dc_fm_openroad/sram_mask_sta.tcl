# Predictive ASAP7 standard cells and SRAM at TT only.
set libs $::env(ASAP7_PDK)/lib_unpacked
foreach f [lsort [glob $libs/*_RVT_TT_nldm*.lib]] {
    read_liberty $f
}
read_liberty $libs/fakeram7_2048x39.lib
read_verilog mapped.v
link_design groq_mem_slice
report_units
create_clock -period 1200 -name core [get_ports clk]
set pins [get_ports {rd_agu* wr_agu* stream_in* rd_req* bank_slp* bank_ds* bank_sd* bank_repair* mbist_en err_inject*}]
set host [expr {[info exists ::env(GROQ_MEM_HOST_WRITE_PORT)] && $::env(GROQ_MEM_HOST_WRITE_PORT)}]
if {$host} {
    # 4 banks, 2048 rows, 128-bit words. The host port is synchronous to core.
    set hp [get_ports host_wr*]
    if {[llength $hp] != 1 + 2 + 11 + 128} {
        error "Unexpected host write port width: [llength $hp]"
    }
    lappend pins {*}$hp
}
set_input_delay -clock core 120 $pins
set_driving_cell -lib_cell INVx1_ASAP7_75t_R -pin Y $pins
set_output_delay -clock core 120 [all_outputs]
set_load 5 [all_outputs]
report_checks -path_delay max -digits 4 >tt_all.rpt
foreach start {mbist_en stream_in_bwe_n* stream_in_data*} {
    set label [string trimright $start *]
    report_checks -from [get_ports $start] -path_delay max -digits 4 >tt_$label.rpt
}
set rams [get_cells -filter {ref_name == fakeram7_2048x39} *]
puts "SRAM_INSTANCES [llength $rams]"
if {$host} {
    # Exclude shorter paths ending at the bank conflict output or AGU state.
    foreach start {host_wr_en host_wr_bank* host_wr_addr* host_wr_data*} {
        set label [string trimright $start *]
        report_checks -from [get_ports $start] -to $rams -path_delay max -digits 4 >tt_$label.rpt
    }
}
report_checks -to $rams -path_delay max -digits 4 >tt_into_ram.rpt
report_checks -from $rams -path_delay max -digits 4 >tt_from_ram.rpt
exit
