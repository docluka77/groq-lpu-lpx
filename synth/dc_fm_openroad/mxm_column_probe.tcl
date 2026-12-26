define_corners tt ss
foreach corner {tt ss} {
    foreach lib [lsort [glob $::env(ASAP7_PDK)/lib_unpacked/*_RVT_[string toupper $corner]_nldm*.lib]] {
        read_liberty -corner $corner $lib
    }
}
read_verilog mapped.v
link_design mxm_column_probe
create_clock -period 1200 -name core [get_ports clk]
set_load 5.0 [all_outputs]
# Only product-register launches to accumulator flops are compared.
set prod [get_cells $::env(PRODUCTS)]
if {[llength $prod] != 256} {error "Unexpected product count"}
foreach corner {tt ss} {
    report_checks -corner $corner -path_delay max -from $prod -digits 4 > ${corner}.rpt
}
exit
