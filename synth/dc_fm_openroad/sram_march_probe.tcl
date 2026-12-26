define_corners tt ss
foreach c {tt ss} {
    foreach f [lsort [glob $::env(ASAP7_PDK)/lib_unpacked/*_RVT_[string toupper $c]_nldm*.lib]] {
      read_liberty -corner $c $f
    }
}
read_verilog mapped.v
link_design groq_sram_macro_sp
create_clock -period 1200 -name core [get_ports clk]
set_load 5.0 [all_outputs]
set pins [get_ports {addr* ce_n we_n bwe_n* wdata* repair_en repair_addr* mbist_en slp_n ds_n sd_n}]
set_input_delay -clock core 120 $pins
set_output_delay -clock core 120 [all_outputs]
set_driving_cell -lib_cell INVx1_ASAP7_75t_R -pin Y $pins
foreach c {tt ss} {
  foreach p {mbist_en ce_n we_n addr* wdata* repair_addr*} {
    set key [string trimright $p *]
    report_checks -corner $c -path_delay max -from [get_ports $p] -digits 4 > ${c}_${key}.rpt
  }
  report_checks -corner $c -path_delay max -digits 4 > ${c}_all.rpt
}
exit
