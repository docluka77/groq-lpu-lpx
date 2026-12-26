define_corners tt ss
foreach c {tt ss} {
    foreach f [lsort [glob $::env(ASAP7_PDK)/lib_unpacked/*_RVT_[string toupper $c]_nldm*.lib]] {
      read_liberty -corner $c $f
    }
}
read_verilog mapped.v
link_design groq_lpu_imem
create_clock -period 1200 -name core [get_ports clk]
# Probe receive capacitance in fF and reserve 10% at each interface.
# Use the real mapped PC driver type. No physical buffering or wire model.
set_load 5.0 [all_outputs]
set pc [get_ports {pc_slice_i*}]
set bundle [get_ports {bundle_o*}]
if {[llength $pc]!=128 || [llength $bundle]!=1152} {error "Wrong ports"}
set_input_delay -clock core 120 $pc
set_output_delay -clock core 120 $bundle
set_driving_cell -lib_cell INVx1_ASAP7_75t_R -pin Y $pc
foreach c {tt ss} {
    report_checks -corner $c -path_delay max -from $pc -to $bundle -digits 4 > ${c}_all.rpt
    foreach b {98 101} {
        set pin [get_ports [format {pc_slice_i[%d]} $b]]
        if {[llength $pin] != 1} {error "Missing PC bit $b"}
        report_checks -corner $c -path_delay max -from $pin -to $bundle -digits 4 > ${c}_pc${b}.rpt
    }
}
exit
